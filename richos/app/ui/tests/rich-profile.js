"use strict";

const fs = require("fs");
const path = require("path");
const { pathToFileURL } = require("url");
const { launchGuardedWebKit } = require("./lib/browser-watchdog");
const { assert, assertEqual, createRun, leaveHome, loadPlaywright, UI_DIR } = require("./lib/harness");
const { runPage } = require("./lib/mac-webview");

async function openApp(browser, theme, width, preset = null, height = 900) {
  const context = await browser.newContext({
    viewport: { width, height }, locale: "en-US", timezoneId: "Etc/UTC",
    reducedMotion: "reduce",
  });
  const page = await context.newPage();
  await page.addInitScript((theme) => {
    localStorage.setItem("richos-theme", theme);
    localStorage.setItem("richos-mock-config", JSON.stringify({ theme, rich_model: "opus" }));
  }, theme);
  if (preset) await page.addInitScript((value) => { window.__RICHOS_MOCK_PRESET__ = value; }, preset);
  await page.goto(pathToFileURL(path.join(UI_DIR, "index.html")).href);
  await leaveHome(page);
  if (!preset) await page.locator(".tl-rich-meta .tl-avatar").first().waitFor();
  return page;
}

async function openFromGreeting(page) {
  const avatar = page.locator(".tl-rich-meta .tl-avatar").first();
  await avatar.click();
  const profile = page.locator("#rich-profile");
  assert(await profile.isVisible(), "clicking Rich's greeting portrait opens the profile");
  return profile;
}

async function main() {
  const run = createRun("Rich's profile");
  const browser = await launchGuardedWebKit(loadPlaywright().webkit, run);
  try {
    await run.check("the docked greeting profile in light and dark has Alex's copy and one continuous divider", async () => {
      for (const theme of ["light", "dark"]) {
        const page = await openApp(browser, theme, 1440);
        const profile = await openFromGreeting(page);
        assertEqual(await profile.locator("h2").innerText(), "Rich Hand", theme);
        assertEqual(await profile.locator(".rich-profile-title").innerText(), "Your AI Chief of Staff & Business Operations Lead", theme);
        assertEqual(await profile.locator(".rich-profile-about").innerText(), "I help you realize your strategic vision. Together with my twin brother Stu I manage a team of specialist AI teammates to get things done. So, I come back to you only when something needs you.", theme);
        assertEqual(await profile.locator("dt").filter({ hasText: "Works with" }).locator("+ dd").innerText(), "Stu (who takes the longer jobs) and the team", theme);
        assertEqual(await profile.locator("dt").filter({ hasText: "Reach him" }).locator("+ dd").innerText(), "Here by text, by voice or on your phone", theme);
        assertEqual(await profile.locator("dt").filter({ hasText: "Thinks with" }).locator("+ dd").innerText(), "Opus", theme);
        await profile.getByText("August 31, 2026", { exact: true }).waitFor();
        assertEqual(await page.evaluate(() => window.RichProfile.reportDetails()),
          "docked, first-launch date shown, current chats shown", theme + " bounded support details");
        const lines = await page.evaluate(() => {
          const stage = document.querySelector("#stage-header");
          const head = document.querySelector("#rich-profile header");
          const panel = document.querySelector("#rich-profile");
          const divider = (el) => {
            const css = getComputedStyle(el);
            const box = el.getBoundingClientRect();
            return [box.bottom, css.borderBottomWidth, css.borderBottomColor];
          };
          return {
            stage: divider(stage), profile: divider(head),
            gap: panel.getBoundingClientRect().left - stage.getBoundingClientRect().right,
            width: panel.getBoundingClientRect().width,
          };
        });
        assertEqual(lines.profile, lines.stage, theme + " divider coordinate, thickness and colour");
        assertEqual(lines.gap, 0, theme + " divider junction");
        assertEqual(lines.width, 400, theme + " panel width");
        const current = profile.locator(".rich-profile-now");
        await current.getByRole("button", { name: /ECS architecture.*Stu is on it/ }).waitFor();
        await current.getByRole("button", { name: /Partner book review.*Stopped/ }).click();
        await page.locator(".nav-thread[data-thread-id='partner'][aria-current='true']").first().waitFor();
        assert(await profile.isHidden(), "opening a chat closes the profile");
        await page.context().close();
      }
    });

    await run.check("the profile never scrolls sideways, at the smallest window and wider, light and dark", async () => {
      // The Mac's WebKit adds the panel's right padding after any box that pokes into it, so a box
      // past the text column is a sideways scrollbar there (Alex's screenshot, 2026-12-08), though
      // Playwright's WebKit does not draw one.
      for (const [width, height] of [[1024, 700], [1180, 700], [1440, 900]]) {
        for (const theme of ["light", "dark"]) {
          const page = await openApp(browser, theme, width, null, height);
          const profile = await openFromGreeting(page);
          await profile.locator(".rich-profile-now-row").first().waitFor();
          const fit = await profile.evaluate((panel) => {
            const body = panel.querySelector(".rich-profile-body");
            const edge = body.getBoundingClientRect().left + body.clientLeft + body.clientWidth - parseFloat(getComputedStyle(body).paddingRight);
            const past = Array.from(body.querySelectorAll("*")).filter((node) => node.getBoundingClientRect().right > edge + 0.5)
              .map((node) => node.getAttribute("class") || node.tagName);
            return { scroll: body.scrollWidth, client: body.clientWidth, past };
          });
          const at = `${width}x${height} ${theme}`;
          assertEqual(fit.past, [], at + " boxes past the text column");
          assert(fit.scroll <= fit.client, `${at}: the profile is ${fit.scroll}px wide in a ${fit.client}px panel`);
          await page.context().close();
        }
      }
      const ran = await runPage(path.join(UI_DIR, "index.html"), `
        const post = (message) => window.webkit.messageHandlers.suite.postMessage(JSON.stringify(message));
        const until = (read) => new Promise((resolve) => { const look = () => { const value = read(); if (value) resolve(value); else setTimeout(look, 50); }; look(); });
        addEventListener("load", async () => {
          try {
            if (window.RichSplash?.state?.shown) window.RichSplash.yieldNow("acceptance-suite");
            await until(() => !document.getElementById("splash"));
            if (window.RichHome?.isOpen()) window.RichHome.hide("acceptance-suite");
            await until(() => document.getElementById("home")?.hidden !== false);
            (await until(() => document.querySelector(".tl-rich-meta .tl-avatar"))).click();
            const body = await until(() => document.querySelector("#rich-profile:not([hidden]) .rich-profile-body"));
            await until(() => body.querySelector(".rich-profile-now-row"));
            await new Promise((resolve) => setTimeout(resolve, 600));
            post({ done: { scroll: body.scrollWidth, client: body.clientWidth } });
          } catch (error) {
            post({ done: { error: String(error) } });
          }
        });`, 90);
      try {
        assertEqual(ran.said.filter((message) => message.became_active), [], "the program became the active app");
        assert(ran.code === 0 && ran.done && !ran.done.error, "the page did not finish (exit " + ran.code + "): " + JSON.stringify(ran.said.slice(-4)) + " " + (ran.stderr || "").slice(-300));
        assert(ran.done.scroll <= ran.done.client, `in the Mac's own webview the profile is ${ran.done.scroll}px wide in a ${ran.done.client}px panel`);
      } finally {
        fs.rmSync(ran.dir, { recursive: true, force: true });
      }
    });

    await run.check("reply names work by keyboard and the profile shares Output's dock and overlay", async () => {
      const page = await openApp(browser, "dark", 1440);
      await page.locator('.nav-thread[data-thread-id="acme"]').first().click();
      const reply = page.locator(".tl-rich-meta").last();
      await reply.getByText("Rich", { exact: true }).waitFor();
      const name = reply.getByRole("button", { name: "Rich Hand: open his profile" });
      assertEqual(await name.count(), 1, "a reply identity is a keyboard stop");
      await name.focus();
      await page.keyboard.press("Enter");
      const profile = page.locator("#rich-profile");
      await profile.waitFor();
      await page.keyboard.press("Escape");
      assert(await profile.isHidden(), "Escape closes the profile");
      assert(await name.evaluate((button) => button === document.activeElement), "Escape returns focus to Rich");
      await name.click();
      await page.locator("#out-top").click();
      assert(await profile.isHidden(), "Output takes the dock");
      await page.locator("#outpanel").waitFor();
      await name.click();
      assert(await page.locator("#outpanel").isHidden(), "the profile takes the dock back");
      await page.setViewportSize({ width: 1100, height: 900 });
      await page.locator("#rich-profile-scrim").waitFor();
      assertEqual(await profile.evaluate((panel) => getComputedStyle(panel).position), "fixed", "narrow window overlays");
      await page.locator("#rich-profile-scrim").click({ position: { x: 600, y: 200 } });
      assert(await profile.isHidden(), "the overlay scrim closes the profile");

      await page.evaluate(() => {
        const messages = document.querySelector("#messages");
        messages.append(window.RichSuiteTools.note(false, true));
        messages.append(window.RichQuestions.render({
          threadId: "acme",
          question: { id: "profile-test", state: "withdrawn", text: "Continue?", options: [], asker: "Stu" },
        }, { showIdentity: () => true, showAvatar: () => true }));
      });
      await page.locator(".suite-note .tl-avatar").click();
      await profile.waitFor();
      await page.keyboard.press("Escape");
      const question = page.locator(".question-row");
      assertEqual(await question.locator(".tl-who").first().textContent(), "Stu · through Rich", "the asker remains named");
      await question.getByRole("button", { name: "Rich Hand: open his profile" }).last().click();
      await profile.waitFor();
      await page.context().close();
    });

    await run.check("the profile stays open when switching chats in the conversation list", async () => {
      const page = await openApp(browser, "light", 1440);
      const profile = await openFromGreeting(page);
      await page.locator('.nav-thread[data-thread-id="acme"]').first().click();
      await page.locator("#messages .tl-prose").filter({ hasText: "Their counter came in this morning" }).waitFor();
      assert(await profile.isVisible(), "the conversation list keeps the profile open");
      await page.context().close();
    });

    await run.check("Talk to Rich mirrors the composer's disabled control", async () => {
      const page = await openApp(browser, "dark", 1440, { voice: "refused" });
      const profile = await openFromGreeting(page);
      const talk = page.locator("#talk-toggle");
      const profileTalk = profile.getByRole("button", { name: "Talk to Rich" });
      assert(await talk.isDisabled(), "the refused voice fixture disables talking");
      assert(await profileTalk.isDisabled(), "the profile also disables talking");
      assertEqual(await profileTalk.getAttribute("aria-disabled"), "true", "availability reaches accessibility");
      await profileTalk.evaluate((button) => button.click());
      assert(await profile.isVisible(), "pressing disabled Talk to Rich leaves the profile open");
      await page.context().close();
    });

    await run.check("the setup portrait opens the profile above the setup sheet and Escape returns to Rich", async () => {
      const page = await openApp(browser, "light", 1440, { setup: "missing-both", dictation: true, videoTools: "downloading", memory: "ready" });
      // Keep the download in progress while testing Escape. Setup focuses Start on completion.
      await page.evaluate(() => window.__RICHOS_MOCK__.setupHold(true));
      await page.locator("#setup-go").click();
      await page.locator("#setup-steps").waitFor();
      await page.evaluate(() => window.__RICHOS_MOCK__.setupEmit({
        state: "started", component: "media-tools", what: "Getting my voice and video tools", index: 1,
        total: 1, received: 300000000, of: 1061655396, counter: "300 MB of 1.06 GB", both_models: true,
      }));
      await page.locator("#setup-rich-avatar").click();
      const profile = page.locator("#setup-sheet #rich-profile");
      assert(await profile.isVisible(), "clicking the portrait opens the setup profile");
      await page.keyboard.press("Escape");
      assert(await profile.isHidden(), "Escape dismisses the profile");
      assert(await page.locator("#setup-sheet").isVisible(), "Escape leaves setup open");
      assertEqual(await page.evaluate(() => document.activeElement.id), "setup-rich-name", "focus returns to Rich's name");
      await page.context().close();
    });
  } finally {
    await browser.close();
    if (run.report()) process.exitCode = 1;
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
