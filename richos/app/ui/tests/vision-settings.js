// RICHVISION IN SETTINGS (round 173): what the row and the sheet say about a permission given on the
// Mac's own card, one press that ends it, the popup brought back and a time that runs out while the
// sheet is open. The page's bridge has no call that gives it.
//
// Run: node vision-settings.js

"use strict";

const fs = require("fs");
const path = require("path");
const { loadPlaywright, createRun, leaveHome, assert, assertEqual, FRAME_STILL, UI_DIR } = require("./lib/harness");

async function sheet(browser, allowed) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  await page.addInitScript(FRAME_STILL);
  await page.addInitScript((v) => { window.__RICHOS_MOCK_PRESET__ = v; }, { visionAllowed: allowed });
  await page.goto("file://" + path.join(UI_DIR, "index.html"));
  await leaveHome(page);
  await page.click("#set-btn");
  await page.waitForSelector("#set-vision-open");
  await page.waitForFunction(() => document.getElementById("set-vision-state").textContent);
  const row = await page.locator("#set-vision-state").innerText();
  await page.click("#set-vision-open");
  await page.waitForSelector("#vision-settings:not([hidden])");
  return { page, row };
}
const said = (page) => page.locator("#vs-now").innerText();

(async () => {
  const { webkit } = loadPlaywright();
  const browser = await webkit.launch();
  const run = createRun("vision-settings");

  await run.check("asks before each job until something else was allowed", async () => {
    const { page, row } = await sheet(browser, {});
    assertEqual([row, await said(page)], ["Asks before each job", "Rich asks before each job."]);
    assert(await page.locator("#vs-end").isHidden(), "nothing to end");
    assertEqual(await page.locator("#vs-popup").getAttribute("aria-pressed"), "true");
    await page.close();
  });

  for (const [state, row, sentence] of [
    [{ allowed: "time", until: "5:12 PM", seconds: 7200 }, "Allowed until 5:12 PM", "Rich uses your Mac without asking until 5:12 PM."],
    [{ allowed: "always" }, "Always allowed", "Rich always uses your Mac without asking."],
  ]) {
    await run.check(row + ", ended in one press", async () => {
      const open = await sheet(browser, state);
      assertEqual([open.row, await said(open.page)], [row, sentence]);
      await open.page.click("#vs-end");
      await open.page.waitForFunction(() => document.getElementById("vs-end").hidden);
      assertEqual(await said(open.page), "Rich asks before each job.");
      assertEqual(await open.page.evaluate(() => document.activeElement.id), "vs-close");
      await open.page.keyboard.press("Escape");
      assert(await open.page.locator("#vision-settings").isHidden(), "Escape closes the sheet");
      await open.page.click("#set-btn");
      assertEqual(await open.page.locator("#set-vision-state").innerText(), "Asks before each job");
      await open.page.close();
    });
  }

  await run.check("an end that could not be saved says that it is still in force and can be pressed again", async () => {
    const { page } = await sheet(browser, { allowed: "always", cannotSave: 1 });
    await page.click("#vs-end");
    await page.waitForSelector("#vs-error:not([hidden])");
    assert((await page.locator("#vs-error").innerText()).includes("Rich still uses your Mac without asking"), "it says so");
    assertEqual(await said(page), "Rich always uses your Mac without asking.");
    await page.click("#vs-end");
    await page.waitForFunction(() => document.getElementById("vs-end").hidden && document.getElementById("vs-error").hidden);
    assertEqual(await said(page), "Rich asks before each job.");
    await page.close();
  });

  await run.check("a press beside the sheet closes it once it is let go there", async () => {
    const { page } = await sheet(browser, {});
    await page.mouse.move(300, 100);
    await page.mouse.down();
    assert(await page.locator("#vision-settings").isVisible(), "still open while the button is down");
    await page.mouse.up();
    assert(await page.locator("#vision-settings").isHidden(), "closed");
    await page.close();
  });

  await run.check("the popup is brought back", async () => {
    const { page } = await sheet(browser, { show: "nothing" });
    assertEqual(await page.locator("#vs-nothing").getAttribute("aria-pressed"), "true");
    await page.click("#vs-popup");
    await page.waitForFunction(() => document.getElementById("vs-popup").getAttribute("aria-pressed") === "true");
    assertEqual(await page.locator("#vs-nothing").getAttribute("aria-pressed"), "false");
    await page.close();
  });

  await run.check("a time that runs out is said without a press", async () => {
    const { page } = await sheet(browser, { allowed: "time", until: "5:12 PM", seconds: 1 });
    await page.evaluate(() => window.RichBridge.invoke("vision_ask_each_job", {}));
    await page.waitForFunction(() => document.getElementById("vs-now").textContent === "Rich asks before each job.");
    await page.close();
  });

  await run.check("no call of a page gives it", () => {
    const source = fs.readFileSync(path.join(__dirname, "../../src-tauri/src/vision.rs"), "utf8");
    const calls = [...source.matchAll(/^pub fn (vision_\w+)\(/gm)].map((m) => m[1]);
    assertEqual(calls.sort(), ["vision_allowed", "vision_ask_each_job", "vision_chart", "vision_form", "vision_open_draft", "vision_show", "vision_stop"]);
    assert(!/fn rv_\w*(give|allow_|press)/.test(source), "nothing the page's side can reach gives it");
  });

  await browser.close();
  if (run.report()) process.exitCode = 1;
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
