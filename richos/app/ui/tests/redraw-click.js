"use strict";

const path = require("node:path");
const { loadPlaywright, createRun, assert, assertEqual, UI_DIR, leaveHome, shellSettled } = require("./lib/harness");

// WebKit decides whether to generate the click. Calling element.click() after a
// refresh would bypass the very decision we need to exercise.
async function pressAcross(page, selector, redraw) {
  const target = page.locator(selector);
  await target.hover();
  await target.evaluate((button) => {
    window.pressed = button;
    window.clicks = [];
    button.addEventListener("click", event => window.clicks.push(event.isTrusted));
  });
  await page.mouse.down();
  try {
    await redraw();
    assert(await target.evaluate(button => button === window.pressed), selector + " remains attached through release");
  } finally {
    await page.mouse.up();
  }
  assertEqual(await page.evaluate(() => window.clicks), [true], selector + " gets exactly one native click");
}

async function working(page) {
  await page.evaluate(() => {
    liveStatus.set("general", "working");
    renderRail();
    renderScopeHeader();
  });
  assertEqual(await page.locator('#rail-nav [data-thread-id="general"] .chat-word').first().textContent(), "Working", "updated before release");
}

async function run() {
  const run = createRun("Click through a live redraw");
  const browser = await loadPlaywright().webkit.launch();
  async function check(name, test) {
    await run.check(name, async () => {
      const page = await browser.newPage({ reducedMotion: "reduce", viewport: { width: 1440, height: 900 } });
      try {
        page.setDefaultTimeout(5000);
        const errors = [];
        page.on("pageerror", error => errors.push(String(error)));
        await page.addInitScript(() => { window.__RICHOS_MOCK_PRESET__ = { output: "round-17" }; });
        await page.goto("file://" + path.join(UI_DIR, "index.html"));
        await leaveHome(page);
        await shellSettled(page);
        await test(page);
        assertEqual(errors, [], "page errors");
      } finally {
        await page.close();
      }
    });
  }

  await check("New chat as the answer changes to Working", async (page) => {
    const company = '.nav-group--entity[data-entity="harbor"]';
    await page.hover(company + " .nav-group-head");
    await pressAcross(page, company + " .nav-group-add", () => working(page));
    assert(await page.locator(company + " .is-draft").isVisible(), "composer is on the new chat");
  });
  await check("Settings during the same refresh", async (page) => {
    await pressAcross(page, "#set-btn", () => working(page));
    assertEqual(await page.getAttribute("#set-btn", "aria-expanded"), "true", "Settings opened");
    assert(await page.locator("#set-menu").isVisible() && await page.locator("#set-techy").isVisible(), "menu and Technical view visible");
    await page.focus("#font-up");
    await page.keyboard.down("Space");
    await page.evaluate(() => {
      window.beforeScale = window.RichTheme.scale();
      window.beforeMenu = document.getElementById("set-menu");
      registerCompanySetting();
    });
    await page.keyboard.up("Space");
    await page.waitForFunction(() => window.beforeMenu !== document.getElementById("set-menu"));
    assert(await page.evaluate(() => window.RichTheme.scale() > window.beforeScale), "Space activated the setting");
    assert(await page.locator("#set-menu").isVisible(), "rebuild kept the menu open");
    assert(await page.locator("#font-up").evaluate(b => b === document.activeElement), "rebuilt menu kept keyboard focus");
  });
  await check("the chat and its actions stay attached to the right chat", async (page) => {
    const row = '#rail-nav [data-thread-id="acme"]';
    await pressAcross(page, row, () => working(page));
    await page.locator(row + '[aria-current="true"]').waitFor();
    const more = row + " + .nav-thread-more";
    await page.focus(more);
    await page.evaluate(() => {
      const group = navTree.groups.find(g => g.threads.some(t => t.id === "acme"));
      group.threads = group.threads.map(t => t.id === "acme" ? { ...t, display_title: "Updated" } : t);
      renderRail();
    });
    assert(await page.locator(more).evaluate(b => b === document.activeElement), "keyboard focus survived");
    await pressAcross(page, more, () => page.evaluate(() => { renderRail(); renderRail(); }));
    const rename = "#thread-menu .menu-item:first-child";
    await page.evaluate(() => renderRail());
    assert(await page.locator(rename).evaluate(b => b === document.activeElement), "open menu retained focus");
    await pressAcross(page, rename, () => page.evaluate(() => renderRail()));
    assertEqual(await page.inputValue("#rail-nav .nav-rename-input"), "Updated", "live anchor and current title");
  });
  await check("no retarget or replay when rows appear above the press", async (page) => {
    const plus = '.nav-group--entity[data-entity="harbor"] .nav-group-add';
    await page.focus(plus);
    await page.hover(plus);
    await page.mouse.down();
    await page.evaluate(() => {
      threadRow("acme").chat = { question_count: 1 };
      renderRail();
    });
    await page.mouse.move(700, 200);
    await page.mouse.up();
    await page.locator('.nav-group--needs [data-thread-id="acme"]').waitFor();
    assertEqual(await page.locator(".is-draft").count(), 0, "release outside cancels the click");
    assertEqual(await page.locator('#rail-nav [data-thread-id="acme"]').count(), 2, "independent shelf and company copies");
  });
  await check("a held press delays a layout shift, releases once and leaves bounded support evidence", async (page) => {
    const plus = '.nav-group--entity[data-entity="harbor"] .nav-group-add';
    await page.focus(plus);
    await pressAcross(page, plus, () => page.evaluate(() => {
      threadRow("acme").chat = { question_count: 1 };
      renderRail();
      renderRail();
    }));
    await page.locator('.nav-group--needs [data-thread-id="acme"]').waitFor();
    await page.locator(".is-draft").waitFor();
    await page.waitForFunction(() => window.RichRedraw.lastDeferredPress());
    await page.click("#set-btn");
    await page.click("#bug-btn");
    await page.fill("#bugdock-input", "Check the button");
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => window.__RICHOS_MOCK_BUG__.calls.some(c => c.cmd === "bug_report_write"));
    const content = await page.evaluate(() => window.__RICHOS_MOCK_BUG__.calls.find(c => c.cmd === "bug_report_write").screen.content);
    assertEqual(content.split("\n")[0], "[Last deferred redraw: sidebar, click observed]", "finite outcome without content or identifiers");
    assert(content.length <= 12000, "existing support limit");
  });
  await check("company overview and profile work list", async (page) => {
    await page.click(".tl-rich-meta .tl-avatar");
    await pressAcross(page, '.rich-profile-now-row[data-id="ecs"]', () => working(page));
    await page.locator('[data-thread-id="ecs"][aria-current="true"]').first().waitFor();
    await pressAcross(page, "#nav-label-northwind", () => page.evaluate(() => renderRail()));
    await pressAcross(page, '#entity-view-thread-list [data-thread-id="acme"]', () => page.evaluate(() => renderEntityRows()));
    await page.locator('[data-thread-id="acme"][aria-current="true"]').waitFor();
  });
  await check("work summary and a live assignment", async (page) => {
    await page.evaluate(() => {
      assignments = { rows: [{ id: "one", state: "running", title: "First", canStop: true }] };
      window.stopped = [];
      stopAssignment = id => window.stopped.push(id);
      renderDrillChip();
    });
    await pressAcross(page, ".drill-chip", () => page.evaluate(() => {
      workerCounts.active++;
      renderDrillChip();
    }));
    const stop = "#slideover .assignment-stop";
    await page.focus(stop);
    await page.evaluate(() => renderSlideOver());
    assert(await page.locator(stop).evaluate(b => b === document.activeElement), "keyboard focus on assignment");
    await pressAcross(page, stop, () => page.evaluate(() => {
      assignments.rows[0].title = "Revised";
      renderSlideOver();
    }));
    await page.locator('#slideover [aria-label="Stop Revised"]').waitFor();
    assertEqual(await page.evaluate(() => window.stopped), ["one"], "stopped exactly the displayed job once");
  });
  await check("worker chip and inspector disclosure", async (page) => {
    await page.click('[data-thread-id="hiring"]');
    const disclosure = page.locator(".tl-duration-btn:not(.tl-duration-btn--static)").first();
    if (await disclosure.getAttribute("aria-expanded") !== "true") await disclosure.click();
    await pressAcross(page, '[id="chip:agt_clark_1"]', () => page.evaluate(async () => {
      await window.RichOutput.reload(); // output revision invalidates even a previously rendered turn
      flushRender();
    }));
    await pressAcross(page, "#insp-chron-toggle", () => page.evaluate(() => renderInspector()));
    assertEqual(await page.getAttribute("#insp-chron-toggle", "aria-expanded"), "true", "opened once");
  });
  await check("Output header, row, file toolbar and open menu", async (page) => {
    await page.click('[data-thread-id="acme"]');
    await page.waitForFunction(() => window.RichOutput.snapshot().count === 9);
    const reload = () => page.evaluate(() => window.RichOutput.reload());
    await pressAcross(page, "#out-top", reload);
    const first = "#op-body .og:first-child .og-head + .orow-wrap";
    await pressAcross(page, first + " .orow", reload);
    await pressAcross(page, "#of-back", reload);
    const more = first + ' [data-act="menu"]';
    await page.focus(more);
    await pressAcross(page, more, reload);
    await page.locator("#op-menu").waitFor();
    await reload();
    assert(await page.locator("#op-menu").evaluate(menu => menu.contains(document.activeElement)), "menu retained focus");
    await page.keyboard.press("Escape");
    assert(await page.locator(more).evaluate(b => b === document.activeElement), "Escape returns to file action");
  });
  await browser.close();
  if (run.report()) process.exitCode = 1;
}

run().catch((error) => { console.error(error); process.exitCode = 1; });
