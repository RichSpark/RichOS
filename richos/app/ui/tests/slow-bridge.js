// **CODE THAT IS ONLY CORRECT WHEN THE BRIDGE IS INSTANT** — the class of defect, with a lever
// that makes it visible on demand.
//
// Two shipped defects were measured on 2026-09-06 by `tom-opus-bw1` while replacing this
// directory's blind waits with real signals, and raised as `esc-20260906T085912Z-4005a6b5`.
// Both were the same shape: an interaction whose correctness depended on a bridge call
// returning before something else happened, which is true in an in-page mock and false on a
// Tauri IPC call. Neither is a test artifact and neither could be seen at zero latency.
//
//   1. A THREAD PRESSED DURING BOOT COULD OPEN A DIFFERENT THREAD. `main.js`'s `init()` painted
//      real, handler-wired `.nav-thread` buttons and then made five more bridge calls before
//      opening the thread the LAST session ended on — over the top of the one the CEO had just
//      pressed, with no error. At 120 ms, pressing "hiring" landed him on "general": Harbor
//      Analytics, "Running", zero turns.
//
//   2. THE UPDATE CONTROL COULD NOT BE REACHED IN ONE KEYSTROKE. `updates.js`'s `openTheRow()`
//      deferred the cue's focus with `setTimeout(..., 0)`, which fired while `#update-install`
//      was still `disabled` by the menu's own in-flight `update_state` read. Focus landed at
//      0 ms of bridge latency and never at 10 ms or more, so §26's "one keystroke from the act"
//      held in a zero-latency fixture and nowhere else.
//
// THE LEVER IS THE POINT OF THIS FILE. `INSTRUMENTED_BRIDGE` puts a fixed latency on every call
// the page makes, wrapped at the ASSIGNMENT of `window.RichBridge` so every caller in the page is
// behind it. A check that is green at 0 ms and green at 400 ms is a check that waited for a
// signal; one that is green at 0 and red at 120 was measuring the machine. Each check below runs
// at THREE latencies — 0, 120 (an ordinary machine, and the number both defects were measured at)
// and 400 (slower still) — and states which, so a green line here is a statement about all three.
//
// WHAT THESE CHECKS ARE NOT. They are not a shorter window. Both fixes removed a DEPENDENCE on
// timing — a restore that yields to a choice, a ticket that abandons a stale chain, a focus bound
// to the control becoming usable — so the assertions below are about outcomes at any latency
// rather than about a race being won more often. If a future change reintroduces a window, these
// go red at 120 and 400 while staying green at 0, which is the signature to look for.
//
// PROVEN TO CATCH THE DEFECTS IT NAMES, not merely observed green. `app/ui/main.js` and
// `app/ui/updates.js` were restored to their pre-fix state at `041eee8`, this file left exactly
// as it stands, and the run reported 6 of its 9 checks red — verbatim, trimmed to the first line
// of each:
//
//     FAIL  a thread pressed during boot is the thread that opens (120ms bridge)
//             pressed "hiring" at +360ms and the conversation on screen is "Harbor Analytics /
//             Running" — the rail marks "general", the model is bound to "general", 0 turn(s)
//     FAIL  a thread pressed during boot is the thread that opens (400ms bridge)
//             pressed "hiring" at +1200ms ... the model is bound to "general", 0 turn(s) painted
//     FAIL  the shell remembers the thread he pressed, not the one the boot would have imposed
//             at 400ms ... the shell would restore "general"
//     FAIL  the update cue puts the hand on the control (0ms bridge)
//     FAIL  the update cue puts the hand on the control (120ms bridge)
//     FAIL  the update cue puts the hand on the control (400ms bridge)
//             the menu's own re-read must not disarm the control it opens onto
//     FAIL  the row's control is never disarmed by the menu's own re-read (400ms bridge)
//             the control was not pressable on 25 of 55 sampled frames
//
// THE THREE THAT STAYED GREEN ARE THE CONTROL CASES, and they are why the list above is evidence
// rather than a suite that fails at everything: the 0 ms thread press was correct before the fix
// (the defect needs latency), and "with no press at all, the boot still restores where the last
// session ended" was correct before it and must stay correct after — a fix that read "never
// restore" would have broken exactly that line.
//
// The cue check goes red at 0 ms as well, and that is not a stricter reading of the old defect —
// it is the same one seen without the fixture's help. The old `setTimeout(0)` fired after the
// microtask that resolved a 0 ms invoke, which is the entire reason the defect was invisible
// here; reading the focus in the SAME synchronous block as the press removes that accident.
//
// Run: node slow-bridge.js   (or `npm test` for every suite in this directory)

"use strict";

const { launchGuardedWebKit } = require("./lib/browser-watchdog");

const path = require("path");
const { loadPlaywright, leaveHome, leaveSplash, createRun, assert, assertEqual, UI_DIR } = require("./lib/harness");

const APP = "file://" + path.join(UI_DIR, "index.html");

/// The latencies every check is run at. 120 is where both defects were measured; 400 is the
/// "slower still" the fix has to survive as well, and it is not a fantasy — it is a laptop
/// swapping, or a spine mid-rotation.
const LATENCIES = [0, 120, 400];

/// A DELIBERATE SLOW RUNNER, WITH A LEDGER: `ms` of latency on every bridge call the page makes,
/// and a record of every call issued and returned.
///
/// Wrapped at the ASSIGNMENT of `window.RichBridge` rather than after load, so it is in front of
/// every caller including the ones `init()` makes before any test code runs. Passed to
/// `page.addInitScript` before `goto`.
///
/// THE LEDGER IS HOW THIS FILE KNOWS THE BOOT IS OVER, and it is here rather than in the product
/// because a test's end state must not need the product to publish one. See `bootDone`.
///
/// `tom-opus-bw1` wrote the latency half first — inline in `contrast.js`, then hoisted into
/// `lib/harness.js` on his branch as `SLOW_BRIDGE`. It is spelled out here rather than imported
/// because that branch is not landed; when it lands, the latency half should become
/// `require("./lib/harness").SLOW_BRIDGE` and the two must not be allowed to drift.
const INSTRUMENTED_BRIDGE = ({ ms, heldCalls }) => {
  // Hold the real replies until the keystrokes for that launch phase have been delivered.
  const gates = new Map();
  for (const name of heldCalls) {
    let release;
    const reply = new Promise((resolve) => { release = resolve; });
    gates.set(name, { reply, release });
  }
  window.__releaseBridgeReply = (name) => gates.get(name).release();
  window.__bridgeIssued = [];
  window.__bridgeReturned = [];
  // The words of every `send_message`, in the order the page issued them (check 9).
  window.__sentTexts = [];
  // ...and in the order they REACHED the backend (check 11). Tauri runs each command as its own
  // task on a multi-threaded runtime, so two calls issued together can arrive in either order.
  window.__sentArrived = [];
  // A latency for each `send_message` in turn, overriding `ms` for that call (check 11).
  window.__sendLags = [];
  let real;
  Object.defineProperty(window, "RichBridge", {
    configurable: true,
    get: () => real,
    set: (v) => {
      real = v;
      const invoke = v.invoke.bind(v);
      v.invoke = async (name, args) => {
        window.__bridgeIssued.push(name);
        let lag = ms;
        if (name === "send_message") {
          window.__sentTexts.push(args && args.text);
          if (window.__sendLags.length) lag = window.__sendLags.shift();
        }
        if (lag > 0) await new Promise((r) => setTimeout(r, lag));
        if (gates.has(name)) await gates.get(name).reply;
        if (name === "send_message") window.__sentArrived.push(args && args.text);
        try {
          return await invoke(name, args);
        } finally {
          window.__bridgeReturned.push(name);
        }
      };
    },
  });
};

/// A NEGATIVE OBSERVATION WINDOW — not a wait for a signal, and named differently on purpose so
/// nobody later "fixes" it into one. Two of the assertions here are that over a stretch of time
/// NOTHING happens: no second thread opens, no control is disarmed. There is no end state to wait
/// for, because the claim is about the absence of one. The number IS the assertion's width.
async function observe(page, ms, why) {
  void why;
  await page.waitForTimeout(ms);
}

async function open(browser, lag, heldCalls = []) {
  const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });
  const errors = [];
  page.on("pageerror", (e) => errors.push("pageerror: " + e.message));
  page.on("console", (m) => {
    if (m.type() === "error") errors.push("console: " + m.text());
  });
  await page.addInitScript(INSTRUMENTED_BRIDGE, { ms: lag, heldCalls });
  await page.goto(APP);
  await leaveHome(page);
  page.__errors = errors;
  return page;
}

/// `init()` HAS RUN TO ITS LAST LINE — not "the app looks ready", which is a different and much
/// earlier fact.
///
/// The end state is `raw_retention`, which `syncRetentionFromBackend()` issues from the very last
/// line of `init()`. Once it has RETURNED, every decision `init()` makes about which screen the
/// CEO is on has been made, and any override it was going to issue has been issued.
///
/// A COMPOSER HOLDING FOCUS IS NOT THIS FACT, and believing it was made the first version of this
/// suite fail against a correct product. `home.js:1037` focuses `#input` when the home screen is
/// hidden — "Focus follows the surface" — so `leaveHome()` satisfies that condition before
/// `init()` has reached its rail, let alone its landing branch. Measured 2026-09-06: at 120 ms
/// the check read `bound: null` on a boot that went on to land perfectly well.
async function bootDone(page) {
  await page.waitForFunction(() => (window.__bridgeReturned || []).indexOf("raw_retention") >= 0, null, {
    timeout: 60000,
  });
}

async function onScreen(page) {
  return page.evaluate(() => {
    const m = window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__() : null;
    return {
      active: (document.querySelector(".nav-thread-row.is-active .nav-thread") || { dataset: {} }).dataset.threadId,
      bound: m ? m.threadId : null,
      entity: ((document.getElementById("scope-entity") || {}).textContent || "").trim(),
      crumb: ((document.getElementById("scope-thread") || {}).textContent || "").trim(),
      turns: document.querySelectorAll("#messages .tl-turn").length,
    };
  });
}

// The rail is usable while startup reads these answers, before it chooses what to restore.
const BOOT_PRESS_PHASES = ["entity_choice", "memory_status", "setup_status"];

async function pressDuringBoot(browser, lag, phase) {
  const page = await open(browser, lag, [phase]);
  await page.waitForSelector('.nav-thread[data-thread-id="hiring"]', { state: "attached" });
  await page.waitForFunction((name) => window.__bridgeIssued.includes(name), phase, { timeout: 60000 });
  const pressedDuringBoot = await page.evaluate((name) => {
    const pending = !window.__bridgeReturned.includes(name) && !window.__bridgeIssued.includes("switch_thread");
    document.querySelector('.nav-thread[data-thread-id="hiring"]').click();
    window.__releaseBridgeReply(name);
    return pending;
  }, phase);
  assert(pressedDuringBoot, `the restore had already started when hiring was pressed during ${phase}`);
  await bootDone(page);
  await page.waitForFunction(() =>
    window.__bridgeReturned.includes("switch_thread") &&
    window.__RICHOS_TIMELINE__().threadId === "hiring" &&
    document.querySelector('.nav-thread-row.is-active .nav-thread[data-thread-id="hiring"]') &&
    document.getElementById("composer-row").dataset.mode !== "opening" &&
    document.querySelector("#messages .tl-turn"),
  null, { timeout: 60000 }).catch((error) => {
    // Let the caller report the actual screen or durable selection when the requested one never lands.
    if (error.name !== "TimeoutError") throw error;
  });
  const on = await onScreen(page);
  const remembered = await page.evaluate(() => window.RichBridge.invoke("active_thread"));
  const errors = page.__errors.slice();
  await page.close();
  return { on, remembered, errors };
}

/// Seed the panel with an update waiting, exactly as `updates.rs` reports one.
const AVAILABLE = {
  state: "available",
  currentVersion: "0.1.1",
  availableVersion: "0.1.2",
  busy: false,
  busyReason: null,
  notes: null,
  pubDate: null,
  downloadedBytes: 0,
  totalBytes: null,
  percent: null,
  endpoint: "",
  endpointIsPlaceholder: true,
  checkedAt: null,
  failure: null,
};

async function withUpdateWaiting(browser, lag) {
  const page = await open(browser, lag);
  await page.waitForSelector(".nav-thread", { state: "attached" });
  await bootDone(page);
  await page.evaluate((v) => window.__RICHOS_MOCK__.updateSet(Object.assign({}, v, { checkedAt: Date.now() }), []), AVAILABLE);
  await page.waitForSelector("#update-cue", { state: "visible" });
  return page;
}

async function main() {
  const run = createRun("slow-bridge — the interactions that were correct only at zero latency");
  const { webkit } = loadPlaywright();
  const browser = await launchGuardedWebKit(webkit, run);

  await run.check("a new chat opened during startup survives the late restore", async () => {
    const page = await open(browser, 0, ["memory_status"]);
    await page.waitForFunction(() => window.__bridgeIssued.includes("memory_status"));
    await page.click("#rail-new-thread");
    await page.click('#new-chat-menu [data-company="northwind"]');
    assertEqual((await onScreen(page)).crumb, "New chat", "the new chat did not open");
    await page.evaluate(() => window.__releaseBridgeReply("memory_status"));
    await bootDone(page);
    assertEqual((await onScreen(page)).crumb, "New chat", "the restore replaced his choice");
    assertEqual(page.__errors, [], "the shell logged errors");
    await page.close();
    return "New chat in Northwind Traders stayed open";
  });

  // ---- 1. a thread pressed during boot is the thread that opens -------------------------
  for (const lag of LATENCIES) {
    await run.check(`a thread pressed during boot is the thread that opens (${lag}ms bridge)`, async () => {
      for (const phase of BOOT_PRESS_PHASES) {
        const r = await pressDuringBoot(browser, lag, phase);
        assertEqual(r.errors, [], `the shell logged errors on the press during ${phase}`);
        assertEqual(
          r.on.bound,
          "hiring",
          `pressed "hiring" during ${phase} and the conversation on screen is ` +
            JSON.stringify(r.on.entity + " / " + r.on.crumb) +
            ` — the rail marks ${JSON.stringify(r.on.active)}, the model is bound to ` +
            `${JSON.stringify(r.on.bound)}, ${r.on.turns} turn(s) painted. A press that opens a ` +
            `different conversation than the one pressed is the defect, not a slow machine`
        );
        assertEqual(r.on.active, "hiring", `the rail marks the thread he pressed during ${phase}`);
        assert(r.on.turns > 0, `and its turns are painted, not the previous thread's: ${r.on.turns}`);
      }
      return `pressed during ${BOOT_PRESS_PHASES.join(", ")} — every one landed on Northwind Traders / "Q4 hiring" with its own turn`;
    });
  }

  // ---- 2. and the shell REMEMBERS the thread he pressed ----------------------------------
  await run.check("the shell remembers the thread he pressed, not the one the boot would have imposed", async () => {
    // A race here does not end when the window is repainted: `switch_thread` is what the NEXT
    // launch restores from, so a boot that issued its own behind his left the wrong thread
    // durably active even on a launch where the screen happened to end up right.
    const out = [];
    for (const lag of LATENCIES.filter((l) => l > 0)) {
      const r = await pressDuringBoot(browser, lag, "memory_status");
      assertEqual(
        r.remembered,
        "hiring",
        `at ${lag}ms the screen shows ${JSON.stringify(r.on.bound)} and the shell would restore ` +
          `${JSON.stringify(r.remembered)} — the next launch would land him somewhere he never chose`
      );
      out.push(`${lag}ms: active_thread = "hiring"`);
    }
    return out.join("; ");
  });

  // ---- 3. ...and the restore itself still happens when he presses nothing -----------------
  await run.check("with no press at all, the boot still restores where the last session ended", async () => {
    // The other half, and the one a fix like this breaks if it is written as "never restore".
    const out = [];
    for (const lag of LATENCIES) {
      const page = await open(browser, lag);
      await bootDone(page);
      const on = await onScreen(page);
      const remembered = await page.evaluate(() => window.RichBridge.invoke("active_thread"));
      assertEqual(on.bound, "general", `at ${lag}ms the boot did not restore the last session's thread`);
      assertEqual(remembered, "general", `at ${lag}ms the shell's own memory disagrees with the screen`);
      assertEqual(page.__errors, [], `the shell logged errors during a plain boot at ${lag}ms`);
      await page.close();
      out.push(`${lag}ms: general`);
    }
    return "restored at " + out.join(", ");
  });

  // ---- 4. the update cue puts the hand on the control -------------------------------------
  for (const lag of LATENCIES) {
    await run.check(`the update cue puts the hand on the control (${lag}ms bridge)`, async () => {
      const page = await withUpdateWaiting(browser, lag);
      // PRESSED AND READ IN ONE SYNCHRONOUS BLOCK — no task turn, no frame, no round trip. This
      // is the strongest form of §26's "one keystroke from the act": the hand is on the control
      // before control returns to the event loop, so there is no window for anything to be
      // waited out. A deferred focus cannot pass this line at any latency, including 0.
      const immediate = await page.evaluate(() => {
        document.getElementById("update-cue").click();
        const go = document.getElementById("update-install");
        return {
          focus: document.activeElement && document.activeElement.id,
          hidden: !!(go && go.hidden),
          disabled: !!(go && go.disabled),
        };
      });
      assertEqual(immediate.disabled, false, "the menu's own re-read must not disarm the control it opens onto");
      assertEqual(
        immediate.focus,
        "update-install",
        "the hand is on the row's own control in the same turn as the press, not one task queue later"
      );
      // AND THE KEYSTROKE REACHES THE COMMAND. Focus on a control that does nothing would be a
      // more elaborate version of the same defect.
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => window.__RICHOS_MOCK__.updateCalls().indexOf("update_install") >= 0, null, {
        timeout: 15000,
      });
      const calls = await page.evaluate(() => window.__RICHOS_MOCK__.updateCalls());
      assertEqual(page.__errors, [], "the shell logged errors between the cue and the command");
      await page.close();
      return `focus landed synchronously on #update-install and Enter issued update_install (${calls.join(", ")})`;
    });
  }

  // ---- 5. the control is never disarmed by the menu's own re-read -------------------------
  await run.check("the row's control is never disarmed by the menu's own re-read (400ms bridge)", async () => {
    // `update_state` is a pure READ (`updates.rs:767` — `refresh_work_verdict` then `snapshot`).
    // Sampling ACROSS the whole round trip is the assertion: at 400 ms there is a third of a
    // second in which the old code offered a dimmed, unpressable button to a CEO who had just
    // been told an update was waiting.
    const page = await withUpdateWaiting(browser, 400);
    await page.evaluate(() => {
      window.__disarmed = [];
      const sample = () => {
        const go = document.getElementById("update-install");
        window.__disarmed.push(!go ? "absent" : go.hidden ? "hidden" : go.disabled ? "disabled" : "live");
        if (window.__sampling) requestAnimationFrame(sample);
      };
      window.__sampling = true;
      document.getElementById("update-cue").click();
      sample();
    });
    await observe(page, 900, "one 400ms round trip and change — the whole length of the re-read the press sets off");
    const seen = await page.evaluate(() => {
      window.__sampling = false;
      return window.__disarmed;
    });
    const bad = seen.filter((s) => s !== "live");
    assert(seen.length > 10, `the sampler ran: ${seen.length} frame(s)`);
    assertEqual(bad, [], `the control was not pressable on ${bad.length} of ${seen.length} sampled frames`);
    assertEqual(page.__errors, [], "the shell logged errors while the row was re-read");
    await page.close();
    return `${seen.length} frames sampled across a 400ms read, live on every one`;
  });

  // ---- 3. a send made while a thread is still opening is not thrown away -----------------
  //
  // THE THIRD DEFECT OF THIS EXACT SHAPE, and it is the one a person actually met. Ray filed
  // it twice — audit-4 #18 and audit-7 row 10 — as "the first Return after clicking into the
  // composer does not send; the second does". His check 0 cost 26 seconds and two Returns on
  // the CEO's own screen.
  //
  // `send()` opened with `if (mainView === "opening") return;`. That view is the window
  // between a thread being asked for and its timeline arriving — six bridge round trips — and
  // through all of it the composer is editable and carries the IDLE placeholder `Talk to
  // Rich…`. At 0 ms of latency the window is a few milliseconds wide and the defect is
  // invisible, which is precisely why it belongs in this file: it is a correctness bug that
  // only exists when the bridge is not instant.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`a send issued while the thread is still opening is honored, not dropped (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag);
      await page.waitForSelector('.nav-thread[data-thread-id="hiring"]', { state: "attached" });
      await bootDone(page);
      // Start from a settled desk on a DIFFERENT thread, so opening "hiring" is a real
      // navigation with a real opening window rather than the boot's own.
      await page.evaluate(() => document.querySelector('.nav-thread[data-thread-id="hiring"]').click());
      await page.waitForFunction(() => document.getElementById("composer-row").dataset.mode !== "opening", null, {
        timeout: 60000,
      });
      const other = await page.evaluate(() => {
        const rows = Array.from(document.querySelectorAll(".nav-thread")).map((n) => n.dataset.threadId);
        return rows.find((id) => id && id !== "hiring") || null;
      });
      assert(other, "the rail offers only one thread, so there is no navigation to type during");

      await page.evaluate((id) => document.querySelector(`.nav-thread[data-thread-id="${id}"]`).click(), other);
      // IN the window, and asserted to be in it rather than assumed: a check that typed after
      // the view had settled would pass without ever touching the defect.
      const during = await page.evaluate(() => ({
        mode: document.getElementById("composer-row").dataset.mode,
        placeholder: document.getElementById("input").placeholder,
        editable: !document.getElementById("input").disabled,
      }));
      assertEqual(during.mode, "opening", "the composer was not in the opening window, so nothing was tested");
      assert(during.editable, "the composer was disabled during the window — then a person could not type into it");

      const SENTENCE = "Check 0: reply with exactly: candidate seven walk begins.";
      await page.evaluate((t) => {
        const i = document.getElementById("input");
        i.focus();
        i.value = t;
        i.dispatchEvent(new Event("input", { bubbles: true }));
      }, SENTENCE);
      await page.keyboard.press("Enter");
      // A person who sees nothing happen presses it again. AT MOST ONE MESSAGE MAY RESULT.
      await page.keyboard.press("Enter");
      await page.keyboard.press("Enter");

      await page.waitForFunction(() => document.getElementById("composer-row").dataset.mode !== "opening", null, {
        timeout: 60000,
      });
      // BOUNDED, AND THE FAILURE IS NAMED RATHER THAN A TIMEOUT. With the replay removed this
      // wait can never be satisfied, and a 60s `waitForFunction` would report "Timeout
      // exceeded" — true, and useless to whoever has to read it. Six call-times is the whole
      // send path (`send_message` plus the events that paint its bubble) with room to spare,
      // and then the state is asserted with the sentence in the message. Verified by removing
      // `replayHeldSend(threadId)` from `openThread`: this check then goes red at both
      // latencies saying his sentence is still sitting in the composer.
      const arrived = await page
        .waitForFunction(
          (t) => Array.from(document.querySelectorAll(".tl-user-text")).some((n) => n.textContent.trim() === t),
          SENTENCE,
          { timeout: 6 * lag + 4000 }
        )
        .then(() => true)
        .catch(() => false);
      if (!arrived) {
        const stuck = await page.evaluate(() => ({
          box: document.getElementById("input").value,
          mode: document.getElementById("composer-row").dataset.mode,
          users: document.querySelectorAll(".tl-user-text").length,
        }));
        throw new Error(
          `the send made during the opening window never arrived: the composer still holds ` +
            `${JSON.stringify(stuck.box)}, the mode is ${JSON.stringify(stuck.mode)} and the thread shows ` +
            `${stuck.users} user message(s). This is audit-7 row 10 — his sentence was thrown away, and ` +
            `the second Return is what a person has to work out for himself`
        );
      }
      const after = await page.evaluate((t) => {
        const mine = Array.from(document.querySelectorAll(".tl-user-text")).filter(
          (n) => n.textContent.trim() === t
        );
        return {
          copies: mine.length,
          box: document.getElementById("input").value,
          thread: window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__().threadId : null,
        };
      }, SENTENCE);
      assertEqual(
        after.copies,
        1,
        `three Returns during the opening window produced ${after.copies} copies of his sentence — ` +
          `one dropped send is a defect and three duplicates is a worse one`
      );
      assertEqual(after.box, "", "the composer still holds a sentence that was sent");
      assertEqual(after.thread, other, `the held send landed on ${JSON.stringify(after.thread)} rather than the thread he typed it for`);
      assertEqual(page.__errors, [], "the shell logged errors while the held send was replayed");

      // Send submits exactly the words present at the press. Subsequent edits are a
      // new draft, even if navigation is still loading.
      await page.evaluate(() => document.querySelector('.nav-thread[data-thread-id="hiring"]').click());
      const mode2 = await page.evaluate(() => document.getElementById("composer-row").dataset.mode);
      assertEqual(mode2, "opening", "the second navigation had no opening window, so this half is testing nothing");
      await page.evaluate(() => {
        const i = document.getElementById("input");
        i.focus();
        i.value = "half a thought";
        i.dispatchEvent(new Event("input", { bubbles: true }));
      });
      await page.keyboard.press("Enter");
      await page.evaluate(() => {
        const i = document.getElementById("input");
        i.value = "half a thought, changed";
        i.dispatchEvent(new Event("input", { bubbles: true }));
      });
      await page.waitForFunction(() => document.getElementById("composer-row").dataset.mode !== "opening", null, {
        timeout: 60000,
      });
      await observe(page, 3 * lag + 400, "a send replayed on arrival would have painted its bubble within three call-times");
      const edited = await page.evaluate(() => ({
        box: document.getElementById("input").value,
        sent: Array.from(document.querySelectorAll(".tl-user-text")).map((n) => n.textContent.trim()),
      }));
      assert(
        edited.sent.includes("half a thought") && !edited.sent.includes("half a thought, changed"),
        `Send changed the submitted words or sent the later draft: ${JSON.stringify(edited.sent.slice(-3))}`
      );
      assertEqual(edited.box, "half a thought, changed", "his edited sentence is no longer in the composer");
      await page.close();
      return (
        `in the opening window the composer reads "${during.placeholder}" and is editable; three Returns ` +
        `produced exactly 1 message, on the right thread, with the box emptied; an edited sentence is ` +
        `left in the box and never sent`
      );
    });
  }

  // ---- 6. the send that CREATES the thread never empties the screen ----------------------
  //
  // THE FOURTH DEFECT OF THIS EXACT SHAPE, and Ray measured this one frame by frame on the
  // real window (candidate .11, §2, frames 04 and 05,
  // `docs/verification/2026-09-19-nightly-1.2.0-nightly.20260918.6-mac-and-android-audit.md`):
  //
  //     +0.28 s  message posted — the send itself is instant
  //     +5.6 s   still fine
  //     +6.3 s → +10.2 s  THE THREAD IS GONE. Replaced by the empty-thread greeting
  //              "I'm Rich — your chief of staff…". His message and the card have vanished.
  //     +10.9 s  message and card are back
  //
  // His words for it: *"Four and a half seconds is long enough to press things."* It is the
  // data-flash failure in its plainest form, and it is worse than a flash: what takes his
  // sentence's place is the screen a person sees when nothing has ever happened here.
  //
  // IT BELONGS IN THIS FILE because it is the same class as the three above — code that is
  // only correct when the bridge is instant. `send()`'s new-thread branch puts a DISPOSABLE
  // bubble in a throwaway model and awaits `openThread`, which builds a fresh model whose
  // `loadTimeline` clears it; from that moment until `send()` resumes AFTER `openThread`
  // returns, the model on screen is empty and `flushRender` draws the greeting over it. At
  // 0 ms the window is a frame or two; the 4.6 s Ray measured is `renderFirstRunNotice` and
  // `drainWorkNotices` waiting on a spine that the pre-prime holds for a whole model turn.
  //
  // The sampler is the assertion. A check that read the screen once, afterwards, would pass
  // against the defect every time — the end state was never wrong.
  //
  // PROVEN TO CATCH IT, measured rather than assumed. `app/ui/main.js` was restored to
  // `05ab7a0c` with this file left exactly as it stands:
  //
  //     PASS  … (0ms bridge)     the greeting on 0 of 150 frames
  //     FAIL  … (120ms bridge)   the first-run greeting was on screen for 8 of 223 frames
  //     FAIL  … (400ms bridge)   the first-run greeting was on screen for 24 of 391 frames
  //
  // **0 ms is the control case and it is supposed to pass**, exactly as the thread-press
  // check's 0 ms case is: the window is the length of the awaits, so with no bridge latency
  // there is nothing to see. And the mock's 130 ms and 400 ms are the floor rather than the
  // measurement — Ray's 4.6 s is those same awaits behind a spine mutex the pre-prime holds
  // for a whole model turn, which no in-page fixture has.
  for (const lag of LATENCIES) {
    await run.check(`the thread never empties to the first-run greeting while his message is in flight (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag);
      await page.waitForSelector(".nav-thread", { state: "attached" });
      await bootDone(page);

      // The flow a person takes: "+ New chat or company", pick the company, type, Return
      // (round 32: the company is picked in the button's own menu).
      await page.evaluate(() => document.getElementById("rail-new-thread").click());
      const picked = await page.evaluate(() => {
        const first = document.querySelector("#new-chat-menu .m-item[data-company]");
        if (!first) return false;
        first.click();
        return true;
      });
      await page.waitForSelector("#entity-view:not([hidden])", { timeout: 6 * lag + 8000 });

      const SENTENCE = "add a line to notes.txt in the QA fixture repository and land it";
      await page.evaluate((sentence) => {
        window.__frames = [];
        const messages = document.getElementById("messages");
        const sample = () => {
          const visible = !!(messages && messages.offsetParent !== null);
          const text = messages ? messages.textContent : "";
          window.__frames.push({
            greeting: visible && text.includes("chief of staff"),
            mine: Array.from(document.querySelectorAll(".tl-user-text")).filter(
              (n) => n.textContent.trim() === sentence
            ).length,
          });
          if (window.__sampling) requestAnimationFrame(sample);
        };
        window.__sampling = true;
        const i = document.getElementById("input");
        i.focus();
        i.value = sentence;
        i.dispatchEvent(new Event("input", { bubbles: true }));
        // PRESSED IN THE SAME BLOCK THE SAMPLER STARTS IN, so the first frame after Return is
        // recorded. Ray's blank opens 6 s in; a sampler that started late would be measuring
        // the recovery rather than the gap.
        i.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
        // **THE FIRST SAMPLE IS AN ANIMATION FRAME, NOT THIS TICK, AND THAT IS A CORRECTION
        // RATHER THAN A CONVENIENCE.** Reading the DOM synchronously here measured a state the
        // browser never presented: `send()` runs `showConversationView()` (which unhides
        // `#messages`) and `scheduleRender()` in this same tick, and the renderer's own
        // `requestAnimationFrame` lands before the next paint — so the synchronous read sees
        // the PREVIOUS thread's DOM under a container that has just been unhidden, for zero
        // painted frames. Measured: exactly 1 greeting frame at 0, 120 and 400 ms, always
        // index 0, always at t+0 ms with the composer still reading `idle`. Sampling from a
        // frame callback registered after the renderer's makes every reading below a statement
        // about a frame that was actually put on screen, which is the only thing Ray could see.
        requestAnimationFrame(sample);
      }, SENTENCE);

      // Keep sampling through the created thread's send and terminal turn. The optimistic
      // bubble alone can appear before the model is replaced and the real send reaches Rich.
      const settled = await page.waitForFunction((sentence) =>
        window.__bridgeReturned.includes("send_message") &&
        [...window.__RICHOS_TIMELINE__().turns.values()].some((turn) => turn.status === "completed") &&
        window.__frames.length > 10 &&
        [...document.querySelectorAll(".tl-user-text")].some((row) => row.textContent.trim() === sentence),
      SENTENCE, { timeout: 60000 }).then(() => true).catch((error) => {
        if (error.name !== "TimeoutError") throw error;
        return false;
      });
      const out = await page.evaluate((sentence) => {
        window.__sampling = false;
        return {
          frames: window.__frames,
          greetingNow: document.getElementById("messages").textContent.includes("chief of staff"),
          copies: Array.from(document.querySelectorAll(".tl-user-text")).filter(
            (n) => n.textContent.trim() === sentence
          ).length,
        };
      }, SENTENCE);

      const frames = out.frames;
      assert(frames.length > 10, `the sampler ran: ${frames.length} frame(s)`);
      assertEqual(page.__errors, [], "the shell logged errors while the thread was created");

      // (a) THE GREETING IS NEVER DRAWN. This is the defect itself.
      const blank = frames.filter((f) => f.greeting).length;
      assertEqual(
        blank,
        0,
        `the first-run greeting was on screen for ${blank} of ${frames.length} sampled frames — ` +
          `his message was replaced by the screen a person sees when nothing has ever happened ` +
          `here (Ray's candidate-.11 §2.2: 4.6 s of it, and long enough to press things)`
      );

      // (b) AND HIS SENTENCE NEVER LEAVES ONCE IT HAS ARRIVED. The greeting is what he saw;
      // the loss of his own words is what made it frightening, and a fix that drew nothing at
      // all in that window would pass (a) while leaving him looking at an empty conversation.
      const appeared = frames.findIndex((f) => f.mine > 0);
      assert(appeared >= 0, "his sentence never appeared at all during the send");
      const vanished = frames.slice(appeared).filter((f) => f.mine === 0).length;
      assertEqual(
        vanished,
        0,
        `his sentence was on screen and then gone again for ${vanished} of ` +
          `${frames.length - appeared} frames after it first appeared`
      );

      // (c) ONE COPY, NEVER TWO. The fix carries the bubble across the model replacement, and
      // a carry that also re-added it would draw the CEO's one sentence twice (§25).
      assertEqual(out.copies, 1, `his sentence is on screen ${out.copies} times after the send`);
      assertEqual(out.greetingNow, false, "the first-run greeting is on screen after his send landed");
      const doubled = frames.filter((f) => f.mine > 1).length;
      assertEqual(doubled, 0, `his sentence was drawn twice on ${doubled} sampled frames`);
      assert(settled, "the turn never finished with his message visible in the created conversation");

      await page.close();
      return (
        `${frames.length} frames sampled across the create-thread-and-send chain` +
        `${picked ? " (company picked from the New chat or company menu)" : " (no company in the menu)"}: ` +
        `the greeting on 0 of them, his sentence present on every frame from ${appeared} onward, one copy`
      );
    });
  }

  // ---- 7. words typed while the launch is still opening his thread stay in the box -------
  //
  // THE FIFTH DEFECT OF THIS EXACT SHAPE (esc-20261020T171021Z-8fd0fca7). After a relaunch the
  // composer is on screen and typable while `init()` is still awaiting the reads in front of
  // its restore (in the test guest, first-send-walk.py's frame at +44 s after the relaunch shows
  // his typed words over a conversation the restore had not yet started opening). The restore's
  // `openThread` then emptied the box: `stashThreadViewState` parks the words only against a
  // thread already on screen, and at launch there is none yet, so they were dropped, and the
  // destination's (empty) draft was put in their place. A person who typed his first sentence
  // in that window saw it vanish, or pressed Send on an empty box and nothing reached Rich.
  //
  // TYPED WITH REAL KEY EVENTS and sent with the Return key, the way a person does it. 0 ms is
  // left out here: these checks use the slow bridge, with the first startup reply gated
  // until typing finishes. Check 9 also gates the switch reply until the second Send.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`words typed while the launch is still opening his thread are kept and sent (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag, ["get_company_name"]);
      await page.waitForSelector("#input", { state: "visible" });
      const SENTENCE = "Please ask my team to read the first line of CLAUDE.md";
      await page.click("#input");
      await page.keyboard.type(SENTENCE);
      // IN the window, and asserted to be in it: typing after the restore had begun would pass
      // without ever touching the defect.
      const during = await page.evaluate(() => ({
        restoring: (window.__bridgeIssued || []).indexOf("switch_thread") >= 0,
        box: document.getElementById("input").value,
      }));
      assertEqual(during.restoring, false, "the launch had already started opening the thread, so nothing was tested");
      assertEqual(during.box, SENTENCE, "the keystrokes did not reach the composer");

      await page.evaluate(() => window.__releaseBridgeReply("get_company_name"));
      await bootDone(page);
      const settled = await page.evaluate(() => ({
        box: document.getElementById("input").value,
        thread: window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__().threadId : null,
      }));
      assertEqual(settled.thread, "general", "the launch did not restore the last session's thread");
      assertEqual(
        settled.box,
        SENTENCE,
        `the words he typed while the launch was opening his thread are gone from the composer ` +
          `(it reads ${JSON.stringify(settled.box)}) — the swallowed first send`
      );

      await page.focus("#input");
      await page.keyboard.press("Enter");
      const arrived = await page
        .waitForFunction(
          (t) => Array.from(document.querySelectorAll(".tl-user-text")).some((n) => n.textContent.trim() === t),
          SENTENCE,
          { timeout: 60000 } // a hang guard: a held or kept send is in the thread or it never will be
        )
        .then(() => true)
        .catch(() => false);
      assert(arrived, "Return on the kept words did not put his message in the conversation");
      const after = await page.evaluate((t) => ({
        copies: Array.from(document.querySelectorAll(".tl-user-text")).filter((n) => n.textContent.trim() === t).length,
        box: document.getElementById("input").value,
      }), SENTENCE);
      assertEqual(after.copies, 1, `his sentence is on screen ${after.copies} times`);
      assertEqual(after.box, "", "the composer still holds a sentence that was sent");
      assertEqual(page.__errors, [], "the shell logged errors while the launch restored his thread");
      await page.close();
      return `typed before the restore began; the words were still in the box on "general" and Return sent them once`;
    });
  }

  // ---- 8. ...and Return pressed in that window sends them, once, to the thread it opens ------
  //
  // WHAT THE TEST GUEST MEASURED WITH REAL KEYS (first-send-walk.py, bundle a7db7f70b): typed and
  // Return pressed while no conversation was open yet; the composer emptied, no message appeared
  // and no PromptReceived row was written. `send()` sent with no thread, `send_message` refused
  // it (`thread_id: String`), and the restore then emptied the box the refusal had put the words
  // back in. The mock used to accept a send with no thread, which is why no check here saw it.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`Return pressed while the launch is still opening his thread sends his words once (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag, ["get_company_name"]);
      await page.waitForSelector("#input", { state: "visible" });
      const SENTENCE = "First send after a relaunch, sent with the Return key";
      await page.click("#input");
      await page.keyboard.type(SENTENCE);
      await page.keyboard.press("Enter");
      const during = await page.evaluate((t) => ({
        restoring: (window.__bridgeIssued || []).indexOf("switch_thread") >= 0,
        box: document.getElementById("input").value,
        shown: Array.from(document.querySelectorAll(".tl-user-text")).some((n) => n.textContent.trim() === t),
      }), SENTENCE);
      assertEqual(during.restoring, false, "the launch had already started opening the thread, so nothing was tested");

      await page.evaluate(() => window.__releaseBridgeReply("get_company_name"));
      await bootDone(page);
      const arrived = await page
        .waitForFunction(
          (t) => Array.from(document.querySelectorAll(".tl-user-text")).some((n) => n.textContent.trim() === t) &&
            window.__RICHOS_TIMELINE__ && window.__RICHOS_TIMELINE__().threadId === "general",
          SENTENCE,
          { timeout: 60000 } // a hang guard: a held or kept send is in the thread or it never will be
        )
        .then(() => true)
        .catch(() => false);
      await observe(page, 6 * lag + 400, "a second copy, or a refusal, would arrive within a few call-times");
      const after = await page.evaluate((t) => ({
        copies: Array.from(document.querySelectorAll(".tl-user-text")).filter((n) => n.textContent.trim() === t).length,
        box: document.getElementById("input").value,
        thread: window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__().threadId : null,
        refused: (document.getElementById("messages").textContent || "").includes("invalid args"),
      }), SENTENCE);
      assert(
        arrived,
        `Return in the launch window never put his message in "general": the composer reads ` +
          `${JSON.stringify(after.box)} and the thread shows ${after.copies} copies — the swallowed first send`
      );
      assertEqual(after.copies, 1, `his sentence is on screen ${after.copies} times`);
      assertEqual(after.box, "", "the composer still holds the sentence that was sent");
      assertEqual(after.refused, false, "a refusal of a send with no thread is on screen");
      assertEqual(page.__errors, [], "the shell logged errors while the held send went out");
      await page.close();
      return (
        `Return pressed before the restore began; his message was ${during.shown ? "on screen at once" : "not yet drawn"}, ` +
        `the box ${JSON.stringify(during.box)}, and it reached "general" once`
      );
    });
  }

  // ---- 9. ...and a second Send while that thread opens never overtakes the held one ------
  //
  // Second review rv-20261020T181204Z-11d18147-df79: the held send went out only when the
  // opening had finished, but `openThread` binds `activeThreadId` before it awaits anything, so a
  // Send pressed in the opening window went straight out FIRST. "Please send the proposal
  // today." then "Correction: do not send it until I approve." reached Rich reversed.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`a Send pressed while the launch opens his thread goes after the held one (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag, ["get_company_name", "switch_thread"]);
      await page.waitForSelector("#input", { state: "visible" });
      const FIRST = "Please send the proposal today.";
      const SECOND = "Correction: do not send it until I approve.";
      await page.click("#input");
      await page.keyboard.type(FIRST);
      await page.keyboard.press("Enter");
      const held = await page.evaluate(() => (window.__bridgeIssued || []).indexOf("switch_thread") < 0);
      assert(held, "the launch had already started opening the thread, so nothing was held");
      await page.evaluate(() => window.__releaseBridgeReply("get_company_name"));
      // The restore has started opening the thread: the opening window, where a Send goes out at once.
      await page.waitForFunction(() => document.getElementById("composer-row").dataset.mode === "opening", null, {
        timeout: 60000, // a hang guard: the restore opens the thread or the boot is broken
      });
      await page.keyboard.type(SECOND);
      const mode = await page.evaluate(() => document.getElementById("composer-row").dataset.mode);
      assertEqual(mode, "opening", "the thread finished opening before the second Send, so the overtaking window was not tested");
      await page.keyboard.press("Enter");
      await page.evaluate(() => window.__releaseBridgeReply("switch_thread"));
      await bootDone(page);
      await page.waitForFunction(() => window.__sentTexts.length >= 2, null, {
        timeout: 60000, // a hang guard: both sends are issued or one was lost
      });
      await observe(page, 6 * lag + 400, "a third, duplicate send would be issued within a few call-times");
      const sent = await page.evaluate(() => window.__sentTexts.slice());
      assertEqual(sent, [FIRST, SECOND], "his two messages reached Rich in a different order from the one he sent them in");
      assertEqual(page.__errors, [], "the shell logged errors while the two sends went out");
      await page.close();
      return `held "${FIRST}", then sent "${SECOND}" in the opening window: send_message issued in his order, once each`;
    });
  }

  // ---- 10. ...and a second Send BEFORE that thread starts opening is held too, behind the first
  //
  // Handover review rv-20261020T191206Z-fa2ee4a4-778c: once one Send was held, every later Send
  // in the same window returned without doing anything, so "Correction: do not send it until I
  // approve." stayed in the box and Rich got only "Please send the proposal today.". Check 9
  // waits for the opening before the second Send, so it never pressed one in this window.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`two Sends pressed before the launch opens his thread both reach it, in order (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag, ["get_company_name"]);
      await page.waitForSelector("#input", { state: "visible" });
      const FIRST = "Please send the proposal today.";
      const SECOND = "Correction: do not send it until I approve.";
      await page.click("#input");
      await page.keyboard.type(FIRST);
      await page.keyboard.press("Enter");
      await page.keyboard.type(SECOND);
      await page.keyboard.press("Enter");
      // Both pressed in the window, and both on screen at once, as any sent message is: read on the
      // next painted frame (a send's bubble is drawn by the animation frame it schedules), and
      // the window asserted at that same reading.
      const during = await page.evaluate(
        () =>
          new Promise((resolve) =>
            requestAnimationFrame(() =>
              requestAnimationFrame(() =>
                resolve({
                  restoring: (window.__bridgeIssued || []).indexOf("switch_thread") >= 0,
                  box: document.getElementById("input").value,
                  shown: Array.from(document.querySelectorAll(".tl-user-text")).map((n) => n.textContent.trim()),
                  sent: window.__sentTexts.slice(),
                })
              )
            )
          )
      );
      assertEqual(during.restoring, false, "the launch had already started opening the thread, so nothing was tested");
      assertEqual(during.box, "", "the second Send before his thread opened left his words in the box");
      assertEqual(during.sent, [], "a send went out before there was a thread to send it to");
      assertEqual(during.shown, [FIRST, SECOND], "his two messages were not both on screen at once, in his order");

      await page.evaluate(() => window.__releaseBridgeReply("get_company_name"));
      await bootDone(page);
      await page.waitForFunction(() => window.__sentTexts.length >= 2, null, {
        timeout: 60000, // a hang guard: both sends are issued or one was lost
      });
      await observe(page, 6 * lag + 400, "a third, duplicate send would be issued within a few call-times");
      const after = await page.evaluate((texts) => ({
        sent: window.__sentTexts.slice(),
        copies: texts.map((t) => Array.from(document.querySelectorAll(".tl-user-text")).filter((n) => n.textContent.trim() === t).length),
        box: document.getElementById("input").value,
        thread: window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__().threadId : null,
      }), [FIRST, SECOND]);
      assertEqual(after.thread, "general", "the launch did not restore the last session's thread");
      assertEqual(after.sent, [FIRST, SECOND], "his two messages did not both reach Rich in the order he sent them");
      assertEqual(after.copies, [1, 1], "each of his messages should be on screen once");
      assertEqual(after.box, "", "the composer still holds a message that was sent");
      assertEqual(page.__errors, [], "the shell logged errors while the two held sends went out");
      await page.close();
      return `both pressed before the restore began, both on screen at once; send_message issued "${FIRST}" then "${SECOND}", once each, to "general"`;
    });
  }

  // ---- 11. ...and they REACH Rich in that order even when the first call is the slower one --
  //
  // Nightly 69, Ray's walk (esc-20261020T225934Z-0d59dda7): the two held sends were ISSUED in his
  // order, which is all checks 9 and 10 assert, and the backend received them reversed — intake 1
  // was "Correction: do not send it until I approve.", intake 2 the proposal, 47 ms apart. Tauri
  // spawns every command as its own task on a multi-threaded runtime (the measurement is in
  // `crates/richos-command/src/lib.rs`), so two `send_message` calls issued in the same tick race
  // each other to the intake log. Here the first call is made four call-times slower than the
  // second, which is that race lost on demand.
  for (const lag of LATENCIES.filter((l) => l > 0)) {
    await run.check(`two held Sends reach Rich in his order when the first call is slower (${lag}ms bridge)`, async () => {
      const page = await open(browser, lag, ["get_company_name"]);
      await page.waitForSelector("#input", { state: "visible" });
      const FIRST = "Please send the proposal today.";
      const SECOND = "Correction: do not send it until I approve.";
      await page.evaluate((l) => { window.__sendLags = [4 * l, 0]; }, lag);
      await page.click("#input");
      await page.keyboard.type(FIRST);
      await page.keyboard.press("Enter");
      await page.keyboard.type(SECOND);
      await page.keyboard.press("Enter");
      const held = await page.evaluate(() => (window.__bridgeIssued || []).indexOf("switch_thread") < 0);
      assert(held, "the launch had already started opening the thread, so nothing was held");
      await page.evaluate(() => window.__releaseBridgeReply("get_company_name"));
      await bootDone(page);
      await page.waitForFunction(() => window.__sentArrived.length >= 2, null, {
        timeout: 60000, // a hang guard: both sends arrive or one was lost
      });
      await observe(page, 6 * lag + 400, "a third, duplicate send would arrive within a few call-times");
      const after = await page.evaluate((texts) => ({
        arrived: window.__sentArrived.slice(),
        copies: texts.map((t) => Array.from(document.querySelectorAll(".tl-user-text")).filter((n) => n.textContent.trim() === t).length),
      }), [FIRST, SECOND]);
      assertEqual(after.arrived, [FIRST, SECOND], "his two messages reached Rich in a different order from the one he sent them in");
      assertEqual(after.copies, [1, 1], "each of his messages should be on screen once");
      assertEqual(page.__errors, [], "the shell logged errors while the two held sends went out");
      await page.close();
      return `first send_message ${4 * lag}ms, second 0ms: Rich received "${FIRST}" then "${SECOND}", once each`;
    });
  }

  // ---- 12. a relaunch whose voice answer is slow still takes his first message ------------
  //
  // THE ENGINE UPDATE, IN THE TEST GUEST (engine-update-walk.py walk10 and walk11, build
  // b4300bb3c, 2026-11-14). After an update the relaunch opens on the home screen in no
  // conversation; he goes in by "Talk to Rich" and sends a message 15 s later. It was put up on
  // screen and never sent: `init()` awaited `voice_readiness` before it made its landing decision,
  // and that call times real decodes on a machine whose speeds are not cached yet (14.3 s an
  // utterance for large-v3-turbo, three tries, then small.en) and returned only after 2 minutes,
  // after the install. Until then `send()` held his message as one pressed before the launch had
  // landed, and the landing, with no conversation to open, put it back in the box.
  //
  // Here `voice_readiness` answers after VOICE_MS, longer than the whole check with both its hang
  // guards, and the rest of the bridge at the given latency. One company and a saved choice, as on
  // the guest.
  const VOICE_MS = 180000;
  const SLOW_VOICE = ([ms, voiceMs]) => {
    window.__sentTexts = [];
    let firstActive = true;
    let real;
    Object.defineProperty(window, "RichBridge", {
      configurable: true,
      get: () => real,
      set: (v) => {
        real = v;
        const invoke = v.invoke.bind(v);
        v.invoke = async (name, args) => {
          if (name === "send_message") window.__sentTexts.push(args && args.text);
          // The launch opens in no conversation (the relaunch's `active_thread` is none).
          if (name === "active_thread" && firstActive) {
            firstActive = false;
            return null;
          }
          await new Promise((r) => setTimeout(r, name === "voice_readiness" ? voiceMs : ms));
          const out = await invoke(name, args);
          if (name === "navigation_tree" && out && out.groups) {
            return Object.assign({}, out, { groups: out.groups.filter((g) => g.entity.id === "northwind") });
          }
          return out;
        };
      },
    });
  };
  for (const lag of [0, 120]) {
    await run.check(`a message sent after going in is sent while voice readiness is still unanswered (${lag}ms bridge)`, async () => {
      const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });
      const errors = [];
      page.on("pageerror", (e) => errors.push("pageerror: " + e.message));
      page.on("console", (m) => {
        if (m.type() === "error") errors.push("console: " + m.text());
      });
      await page.addInitScript(SLOW_VOICE, [lag, VOICE_MS]);
      await page.addInitScript(() => {
        window.__RICHOS_MOCK_PRESET__ = { memory: "ready", chosenEntity: "northwind" };
        window.__RICHOS_LAUNCH__ = Object.freeze({ kind: "fresh", ordinal: 2 });
      });
      await page.goto(APP);
      await leaveSplash(page);
      await page.waitForSelector("#home-enter", { state: "visible", timeout: 30000 });
      await page.click("#home-enter");
      // In, as he goes in; the company's new chat is where his first message goes. A hang guard,
      // not an assertion: the outcome below says what happened.
      await page
        .waitForFunction(() => !document.getElementById("entity-view").hidden, null, { timeout: 30000 })
        .catch(() => {});
      const SENTENCE = "Reply with one word: received.";
      await page.click("#input");
      await page.keyboard.type(SENTENCE);
      await page.keyboard.press("Enter");
      const sent = await page
        .waitForFunction((t) => window.__sentTexts.includes(t), SENTENCE, { timeout: 60000 }) // a hang guard: sent at once, or held until voice answers
        .then(() => true)
        .catch(() => false);
      const after = await page.evaluate((t) => ({
        sent: window.__sentTexts.slice(),
        box: document.getElementById("input").value,
        thread: window.__RICHOS_TIMELINE__ ? window.__RICHOS_TIMELINE__().threadId : null,
        copies: Array.from(document.querySelectorAll(".tl-user-text")).filter((n) => n.textContent.trim() === t).length,
        talk: !document.getElementById("talk-toggle").hidden,
      }), SENTENCE);
      assert(
        sent,
        `his message was not sent while voice readiness was unanswered: send_message carried ` +
          `${JSON.stringify(after.sent)}, the box reads ${JSON.stringify(after.box)}, the conversation is ` +
          `${JSON.stringify(after.thread)} and shows it ${after.copies} time(s)`
      );
      assert(after.thread && after.thread !== "general", `it was not sent in a new conversation: ${JSON.stringify(after.thread)}`);
      assertEqual(after.copies, 1, `his sentence is on screen ${after.copies} times`);
      assertEqual(after.box, "", "the composer still holds the sentence that was sent");
      assertEqual(errors, [], "the shell logged errors");
      await page.close();
      return `went in on the relaunch's home screen, sent "${SENTENCE}" with voice_readiness still unanswered: sent once, to ${after.thread}`;
    });
  }

  // Pause the launch before it chooses a destination, independently of machine speed.
  // A company with existing chats has no active thread on a fresh process launch.
  const entryCases = ["two companies", "three companies", "mid-word", "after movement", "plain Return",
    "insert text", "input method", "menu click", "menu shortcut", "menu cancel",
    "menu A", "menu B", "menu D", "menu E", "menu H", "menu I", "menu round trip"];
  const companyCases = ["typing space", "typing return", "held space", "held return", "overview", "search company", "overlap"];
  for (const scenario of [
    ...entryCases, "empty composer", "sole", "pick", "cancel", "restore", "creating", "wrong company", "hand choice", "after", ...companyCases,
  ]) {
    await run.check("first Send on relaunch: " + scenario, async () => {
      const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });
      const errors = [];
      page.on("pageerror", (e) => errors.push(e.message));
      try {
        await page.addInitScript(([mode, count]) => {
          window.__RICHOS_MOCK_PRESET__ = { memory: "ready", chosenEntity: "harbor" };
          window.__RICHOS_LAUNCH__ = Object.freeze({ kind: "fresh", ordinal: 2 });
          const log = window.launchLog = { creates: [], sends: [], files: [] };
          const boot = new Promise(resolve => { window.finishBoot = resolve; });
          const creating = new Promise(resolve => { window.finishCreate = resolve; });
          let bridge;
          Object.defineProperty(window, "RichBridge", {
            configurable: true,
            get: () => bridge,
            set(v) {
              bridge = v;
              const invoke = v.invoke.bind(v);
              v.invoke = async (cmd, args) => {
                if (cmd === "memory_status") await boot;
                if (cmd === "create_thread_in" && mode === "wrong company") {
                  log.creates.push(args.entityId);
                  return "general"; // Harbor, although the user chose Northwind
                }
                if (cmd === "active_thread" && mode !== "restore" && !mode.startsWith("menu") && !log.creates.length) return null;
                if (cmd === "create_thread_in") {
                  log.creates.push(args.entityId);
                  if (mode === "creating") await creating;
                }
                if (cmd === "commit_attachments") log.files.push(args.threadId);
                if (cmd === "send_message") log.sends.push([args.threadId, args.text]);
                const out = await invoke(cmd, args);
                if (cmd === "navigation_tree") {
                  if (mode === "overlap" && log.created) {
                    // Capture the projection before delaying delivery. A focus read starts
                    // after the create read, but neither has returned when we release it.
                    if (!window.releaseCreated) await new Promise(r => { window.releaseCreated = r; });
                    else if (!window.releaseFocus) await new Promise(r => { window.releaseFocus = r; });
                  }
                  if (mode !== "restore" && !mode.startsWith("menu") && !log.creates.length) out.active = null;
                  if (count) {
                    const companies = count === 2 ? ["northwind", "harbor"] : ["northwind", "lumen", "harbor"];
                    out.groups = out.groups.filter(g => companies.includes(g.entity.id));
                  }
                  if (["sole", "creating", "after"].includes(mode)) out.groups = out.groups.filter(g => g.entity.id === "harbor");
                }
                if (cmd === "create_thread_in") log.created = out;
                return out;
              };
            },
          });
        }, [scenario, entryCases.includes(scenario) ? (scenario === "two companies" ? 2 : 3) : 0]);
        await page.goto(APP);
        await leaveSplash(page);
        await page.waitForSelector("#home-enter");
        if (entryCases.includes(scenario)) {
          const menu = scenario.startsWith("menu");
          const crossing = scenario === "mid-word";
          const picker = menu ? "#new-chat-menu" : "#entity-picker";
          const rows = page.locator(picker + " [data-company]");
          if (!crossing) {
            await page.evaluate(() => window.finishBoot());
            await page.waitForFunction(() => launchLanded);
          }
          await page.keyboard.press("Enter");
          await page.waitForSelector("#input");
          if (menu) {
            await page.evaluate(() => drafts.set("hiring", "Hiring notes"));
            await page.keyboard.type("Draft in the existing chat");
            if (scenario === "menu click") await page.click("#rail-new-thread");
            else await page.keyboard.press("Meta+n");
          }
          if (crossing) {
            await page.keyboard.type("Wh");
            await page.evaluate(() => window.finishBoot());
          }
          await page.waitForSelector(picker);
          const n = scenario === "two companies" ? 2 : 3;
          assertEqual(await rows.count(), n, "multiple choices");
          if (scenario === "menu D") {
            assertEqual(await page.locator("[data-highlighted]").count(), 0, "nothing selected on open");
            await page.keyboard.press("Enter");
            assert(await page.isVisible(picker), "plain Return left the menu open");
            await page.keyboard.press("ArrowDown");
            assert(await rows.first().evaluate(b => b.hasAttribute("data-highlighted")), "first Down lands on first company");
            const first = await rows.first().getAttribute("data-company");
            await page.keyboard.press("Enter");
            assertEqual(await page.evaluate(() => draftEntityId), first, "fresh Return chooses the first company");
            return "explicit keyboard choice";
          }
          if (scenario === "menu I") {
            await page.evaluate(() => {
              document.getElementById("first-run").hidden = false;
              workerCounts.active = 3;
              assignments.rows = [{}];
              savedWork.items = [{}];
            });
            await page.keyboard.type("hello");
            assertEqual(await page.evaluate(() => [document.getElementById("first-run").hidden,
              workerCounts.active, assignments.rows.length, savedWork.items.length]), [true, 0, 0, 0], "no previous company offer or counts");
            return "cleared old chat state";
          }
          const dropPlan = async () => {
            await page.evaluate(() => window.__RICHOS_MOCK__.dropFiles([{ name: "plan.txt", bytes: [104, 105] }]));
            await page.waitForFunction(() => RichAttachments.hasItems() && !RichAttachments.forSend().busy);
          };
          if (scenario === "menu E") {
            await dropPlan();
            await rows.first().click();
            assertEqual(await page.evaluate(() => RichAttachments.forSend()?.names), ["plan.txt"], "file accompanies company choice");
            return "dropped file follows New chat";
          }
          if (["menu A", "menu B", "menu H", "menu round trip"].includes(scenario)) {
            const visit = async id => {
              await page.click('.nav-thread[data-thread-id="' + id + '"]');
              await page.waitForFunction(id => activeThreadId === id && mainView === "conversation", id);
              assertEqual(await page.evaluate(() => timelineModel.threadId), id, "timeline bound to the visited chat");
            };
            const roundTrip = scenario === "menu round trip";
            const words = "Ask Lumen about the merger price";
            if (roundTrip) await dropPlan();
            await page.keyboard.type(words);
            if (scenario === "menu B") await page.keyboard.press("Enter");
            if (scenario === "menu H") await page.keyboard.press("Escape");
            if (scenario !== "menu H") {
              await visit("hiring");
              assertEqual(await page.inputValue("#input"), "Hiring notes", "another chat keeps its own draft");
              assert(!await page.evaluate(() => RichAttachments.hasItems()), "no files leaked");
            }
            await visit("general");
            assertEqual(await page.inputValue("#input"), "Draft in the existing chat", "original chat keeps its own draft");
            if (scenario === "menu H") {
              await page.keyboard.press("Enter");
              await page.waitForFunction(() => launchLog.sends.length);
              assertEqual(await page.evaluate(() => launchLog.sends), [["general", "Draft in the existing chat"]], "only the original draft sent");
            }
            await page.keyboard.press("Meta+n");
            assertEqual(await page.inputValue("#input"), words, "New chat has its own draft");
            if (roundTrip) {
              assertEqual(await page.evaluate(() => RichAttachments.forSend()?.names), ["plan.txt"], "file restored");
              await page.keyboard.press("Tab");
              await page.keyboard.press("ArrowDown");
              const company = await rows.nth(1).getAttribute("data-company");
              await page.keyboard.press("Enter");
              assertEqual(await page.inputValue("#input"), words, "choice brings only the new message");
              await page.keyboard.press("Enter");
              await page.waitForFunction(() => launchLog.sends.length);
              const result = await page.evaluate(() => launchLog);
              assertEqual(result.creates, [company], "one chat in the chosen company");
              assertEqual(result.files, [result.created], "file reached the new chat once");
              assertEqual(result.sends.length, 1, "one send");
              assert(result.sends[0][0] === result.created && result.sends[0][1].startsWith(words), "new words reached that chat");
            } else if (scenario !== "menu H") assertEqual(await page.evaluate(() => launchLog.sends), [], "nothing sent on navigation");
            assertEqual(errors, [], "no page errors");
            return "separate drafts across navigation";
          }
          if (scenario === "menu cancel") {
            await page.keyboard.press("Escape");
            assertEqual(await page.inputValue("#input"), "Draft in the existing chat", "cancel restores the draft");
            await page.keyboard.press("Meta+n");
            await page.keyboard.type("Keep this separate");
            await page.keyboard.press("Enter");
            await page.keyboard.press("Escape");
            assertEqual(await page.inputValue("#input"), "Keep this separate", "held text returned to its own box");
            assertEqual(await page.evaluate(() => launchLog.sends), [], "nothing sent to the old chat");
            assertEqual(errors, [], "no page errors");
            return "cancelled before and after typing";
          }
          if (scenario === "plain Return" || scenario === "menu shortcut") {
            await page.keyboard.press("Enter");
            assert(await page.isVisible(picker), "Return alone cannot choose a company");
            assertEqual(await page.evaluate(() => launchLog.sends), [], "Return did not send to the previous chat");
          }
          if (scenario === "after movement") await page.keyboard.press("ArrowDown");
          const text = scenario === "input method" ? "日本語 11?" : scenario === "after movement" ? "1 + 2 = 3!" : "What is 11 plus 11?";
          if (scenario === "input method") {
            // WebKit's Playwright interface commits text but cannot start a native IME.
            await page.evaluate(() => document.activeElement.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true })));
            await page.keyboard.insertText("日本語");
            await page.evaluate(() => document.activeElement.dispatchEvent(
              new KeyboardEvent("keydown", { key: "Enter", isComposing: true, bubbles: true })));
            await page.evaluate(() => document.activeElement.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true })));
            await page.keyboard.type(" 11?");
          } else if (scenario === "insert text") {
            await page.keyboard.insertText(text);
          } else {
            await page.keyboard.type(crossing ? text.slice(2) : text);
          }
          assertEqual(await page.inputValue("#input"), text, "the entire sentence is in the composer");
          assert(await page.isVisible(picker), "typing did not choose");
          assertEqual(await page.evaluate(() => document.activeElement.id), "input", "native text input keeps focus");
          await page.keyboard.press("Enter");
          assertEqual(await page.evaluate(() => launchLog), { creates: [], sends: [], files: [] }, "no destination before an answer");
          assertEqual(await page.inputValue("#input"), "", "the message is held");
          await page.waitForSelector(".wait-head");
          const company = await rows.nth(1).getAttribute("data-company");
          if (scenario === "two companies" || scenario === "menu click") await rows.nth(1).click();
          else {
            await page.keyboard.press("Tab");
            await page.keyboard.press("ArrowDown");
            await page.keyboard.press("Enter");
          }
          await page.waitForFunction(() => launchLog.sends.length);
          const result = await page.evaluate(() => launchLog);
          assertEqual(result.creates, [company], "only the chosen company");
          assertEqual(result.sends, [[result.created, text]], "delivered in full, once");
          if (menu) {
            await page.click('.nav-thread[data-thread-id="general"]');
            await page.waitForFunction(() => activeThreadId === "general" && mainView === "conversation");
            assertEqual(await page.inputValue("#input"), "Draft in the existing chat", "old draft stayed in its chat");
          }
          assertEqual(errors, [], "no page errors");
          return "typed before choosing, sent once to the second company";
        }
        if (scenario === "empty composer") {
          // Let startup finish on Home, then enter without typing or sending.
          await page.evaluate(() => window.finishBoot());
          await page.waitForFunction(() => launchLanded);
          await page.keyboard.press("Enter");
          await page.waitForSelector("#entity-picker");
          const rows = page.locator("#entity-picker .picker-item");
          assertEqual(await page.locator("#entity-picker [data-highlighted]").count(), 0, "nothing selected yet");
          assert(await page.isVisible("#entity-picker-note"), "keyboard hint is visible");
          const company = await rows.first().getAttribute("data-company");
          await page.keyboard.press("ArrowDown");
          await page.keyboard.press("Enter");
          await page.waitForSelector("#entity-view:not([hidden])");
          assertEqual(await page.evaluate(() => draftEntityId), company, "Return chose the first company");
          assertEqual(await page.evaluate(() => launchLog.sends), [], "choosing a company did not send a message");
          assertEqual(errors, [], "no page errors");
          return "ArrowDown and Return chose the first company";
        }
        await page.keyboard.press("Enter");
        await page.waitForSelector("#input");
        const submit = async (text, file) => {
          await page.fill("#input", text);
          if (file) {
            await page.evaluate(name => window.__RICHOS_MOCK__.dropFiles([
              { name, bytes: [37, 80, 68, 70, 45, 49, 46, 55, 10, 37, 226, 227, 207, 211, 10] },
            ]), file);
            await page.waitForFunction(() => {
              const tray = window.RichAttachments.forSend();
              return tray && !tray.busy;
            });
          }
          if (scenario === "sole" && text === "first") await page.click("#send");
          else await page.keyboard.press("Enter");
        };
        const log = () => page.evaluate(() => window.launchLog);
        const release = () => page.evaluate(() => window.finishBoot());
        if (companyCases.includes(scenario)) {
          await page.click("#input");
          await page.keyboard.type("first message");
          if (scenario === "held return") await page.keyboard.down("Enter");
          else await page.keyboard.press("Enter");
          if (scenario === "overview" || scenario === "search company") {
            if (scenario === "overview") await page.click("#nav-label-northwind");
            else {
              await page.keyboard.press("Meta+k");
              await page.keyboard.type("Northwind");
              await page.click('.srch-nav[data-key^="entity:northwind:"]');
            }
            await release();
            await page.waitForFunction(() => launchLanded);
            assertEqual((await log()).creates, [], "viewing a company gave no send authority");
            assertEqual((await log()).sends, [], "no delivery from an overview");
            assertEqual(await page.inputValue("#input"), "first message", "unsent draft retained");
            assert(await page.isVisible("#entity-view"), "overview opened");
            assert(await page.isVisible("#composer-blocked"), "the returned draft is explained");
            return "overview only";
          }
          if (scenario.startsWith("typing")) await page.keyboard.type("and pl");
          if (scenario === "held space") await page.keyboard.down("Space");
          await release();
          await page.waitForSelector("#entity-picker");
          let company = "northwind";
          if (scenario === "overlap") {
            // A still older response cannot roll back the row once the create read lands.
            await page.evaluate(() => {
              const invoke = RichBridge.invoke.bind(RichBridge);
              let delay = true;
              RichBridge.invoke = async (cmd, args) => {
                if (cmd !== "navigation_tree" || !delay) return invoke(cmd, args);
                delay = false;
                const tree = await invoke(cmd, args);
                await new Promise(r => { window.releaseOld = r; });
                return tree;
              };
              window.oldRead = refreshNavigation();
            });
            await page.waitForFunction(() => !!window.releaseOld);
            await page.click('#entity-picker [data-company="northwind"]');
            await page.waitForFunction(() => !!window.releaseCreated);
            await page.evaluate(() => window.dispatchEvent(new Event("focus")));
            await page.waitForFunction(() => !!window.releaseFocus);
            await page.evaluate(() => window.releaseCreated());
            await page.waitForFunction(() => launchLog.sends.length || !document.getElementById("composer-blocked").hidden);
            assertEqual((await log()).sends.length, 1, "the verified chat is usable while a newer read is pending");
            const binding = await page.evaluate(async () => {
              window.releaseOld();
              await window.oldRead;
              window.releaseFocus();
              return threadRow(launchLog.created)?.entity_id;
            });
            assertEqual(binding, "northwind", "a late pre-create snapshot did not roll back the sidebar");
          } else {
            if (scenario === "typing space") await page.keyboard.type("ease check them");
            if (scenario === "typing return") {
              await page.keyboard.type("ease");
              await page.keyboard.press("Enter");
            }
            assertEqual((await log()).creates, [], "typing must not answer the company question");
            assertEqual(await page.evaluate(() => document.activeElement.id), "input", "the caret stays in the composer");
            if (scenario === "typing space") {
              assertEqual(await page.inputValue("#input"), "and please check them", "no lost letters");
              await page.click('#entity-picker [data-company="northwind"]');
            } else {
              await page.keyboard.press("Tab");
              assert(await page.locator("#entity-picker .picker-item:first-child").evaluate(b => b.hasAttribute("data-highlighted")),
                "Tab deliberately enters the company list");
              await page.keyboard.press("ArrowDown");
              const second = page.locator("#entity-picker .picker-item").nth(1);
              assert(await second.evaluate(b => b.hasAttribute("data-highlighted")), "ArrowDown selected the second company");
              company = await second.getAttribute("data-company");
              if (scenario.startsWith("held")) {
                const key = scenario === "held space" ? "Space" : "Enter";
                await page.keyboard.down(key); // repeat of the key pressed in the composer
                await page.keyboard.up(key);
                assertEqual((await log()).creates, [], "a key held on entry cannot choose a company");
              }
              if (scenario === "held space") {
                await page.keyboard.press("Space");
                assertEqual((await log()).creates, [], "Space edits text even after moving the choice");
                await page.keyboard.press("Tab");
                await page.keyboard.press("ArrowDown");
              }
              await page.keyboard.press("Enter");
            }
          }
          const expected = scenario === "typing return" ? ["first message", "and please"] : ["first message"];
          await page.waitForFunction(n => launchLog.sends.length >= n, expected.length);
          const result = await log();
          assertEqual(result.creates, [company], "one chat in the company deliberately chosen");
          assertEqual(result.sends, expected.map(text => [result.created, text]), "ordered delivery exactly once");
          assertEqual(errors, [], "no page errors");
          return "verified selection and single delivery";
        }
        if (scenario === "after") {
          await release();
          await page.waitForSelector("#entity-view");
        }
        const files = ["restore", "creating", "cancel"].includes(scenario);
        await submit("first", files && "first.pdf");
        if (files) {
          await page.waitForSelector('.tl-user.is-pending .yf-main[title="first.pdf"]');
          assertEqual(await page.locator(".tl-user.is-pending .tl-user-text").innerText(), "first", "words beside the first dropped file");
        }
        if (scenario !== "after") {
          if (scenario === "creating") {
            await release();
            await page.waitForFunction(() => launchLog.creates.length || document.querySelector("#input").value === "first");
            assertEqual((await log()).creates, ["harbor"], "one new chat is opening");
          }
          await submit("second", files && "second.pdf");
          await page.fill("#input", "still typing");
          assertEqual((await log()).sends, [], "nothing went out before a destination was ready");
          if (scenario === "hand choice") {
            await page.click("#rail-new-thread");
            await page.click('#new-chat-menu .m-item[data-company="northwind"]');
          }
          await release();
        }
        if (["pick", "cancel", "wrong company"].includes(scenario)) {
          await page.waitForSelector("#entity-picker");
          assertEqual((await log()).creates, [], "no guess from the saved company");
          assertEqual(await page.inputValue("#input"), "still typing", "held words stay out of the draft");
          await page.waitForSelector(".wait-head");
          assertEqual(await page.locator(".wait-head").innerText(), "Sending your message", "waiting is visible");
          assertEqual(await page.locator(".tl-user-text").count(), 2, "both messages visible behind the question");
          if (scenario === "cancel") {
            await page.keyboard.press("Escape");
            assertEqual(await page.inputValue("#input"), "first\n\nsecond\n\nstill typing", "cancel returns all words");
            await page.waitForSelector("text=Canceled. Nothing was sent.");
            // Cancellation updates the notice synchronously and schedules the timeline paint.
            await page.waitForSelector(".tl-user.is-pending", { state: "detached" });
            assertEqual(await page.locator(".tl-user-text").count(), 0, "no false sent bubbles");
            assertEqual(await page.evaluate(() => window.RichAttachments.forSend().names), ["first.pdf", "second.pdf"], "files returned");
            assertEqual(await log(), { creates: [], sends: [], files: [] }, "cancel sent nothing");
            await page.evaluate(() => window.__RICHOS_MOCK__.dropFiles([
              { name: "third.pdf", bytes: [37, 80, 68, 70, 45, 49, 46, 55] },
            ]));
            await page.waitForFunction(() => window.RichAttachments.forSend()?.attachments.length === 3);
            await page.keyboard.press("Enter");
            await page.waitForSelector("#entity-picker");
            assertEqual((await log()).sends, [], "retry still needs a company");
            await page.click('#entity-picker [data-company="northwind"]');
            await page.waitForFunction(() => launchLog.sends.length);
            const retry = await log();
            assertEqual(retry.creates, ["northwind"], "retry went only to the chosen company");
            assertEqual(retry.sends.length, 1, "one explicit retry");
            assertEqual(retry.files, [retry.created, retry.created], "both staging folders followed the retry");
            const [id, body] = retry.sends[0];
            assert(id === retry.created && body.startsWith("first\n\nsecond\n\nstill typing") &&
              body.includes("first.pdf") && body.includes("second.pdf"), "retry carried all words and files");
            assert(body.indexOf("second.pdf") < body.indexOf("third.pdf"), "a later drop follows both restored drafts");
            await page.waitForSelector('.tl-user:not(.is-pending) .yf-main[title="third.pdf"]');
            assertEqual(await page.locator(".tl-user .yf-main").evaluateAll(buttons => buttons.map(b => b.title)),
              ["first.pdf", "second.pdf", "third.pdf"], "the joined drafts retain tray order");
            return "Escape restored both messages and their files before an explicit retry";
          }
          await page.click('#entity-picker [data-company="northwind"]');
          if (scenario === "wrong company") {
            await page.waitForSelector("#composer-blocked");
            assertEqual((await log()).sends, [], "a mismatched row never receives the launch queue");
            assertEqual(await page.inputValue("#input"), "first\n\nsecond\n\nstill typing", "failure returned the words");
            return "refused a chat bound to a different company";
          }
        }
        await page.evaluate(() => window.finishCreate());
        const count = scenario === "after" ? 1 : 2;
        await page.waitForFunction(n => launchLog.sends.length >= n || document.querySelector("#input").value.startsWith("first"), count);
        const result = await log();
        const thread = scenario === "restore" ? "general" : result.created;
        assertEqual(result.creates, scenario === "restore" ? [] : [["pick", "hand choice"].includes(scenario) ? "northwind" : "harbor"], "only the intended chat created");
        assert(thread, "a real thread");
        assertEqual(result.sends.map(([id, text]) => [id, text.split("\n")[0]]),
          ["first", "second"].slice(0, count).map(text => [thread, text]), "sent once each in order");
        if (files) {
          assertEqual(result.files, [thread, thread], "files committed to the chosen chat");
          for (const [i, name] of ["first.pdf", "second.pdf"].entries()) {
            assert(result.sends[i][1].includes(name) && !result.sends[1-i][1].includes(name), "each Send owns its files");
          }
        }
        if (scenario === "restore") {
          const card = page.locator('.tl-user:not(.is-pending) .yf-main[title="first.pdf"]');
          await card.click();
          const actions = await page.evaluate(() => window.__RICHOS_MOCK__.attachCalls().filter(c => c.cmd === "user_file"));
          assertEqual(actions.map(a => [a.threadId, a.index, a.action]), [[thread, 0, "open"]], "one open in the restored thread");
          assertEqual(actions[0].turnId, await card.evaluate(b => b.closest(".tl-turn").dataset.turnId), "the first held turn owns the click");
        }
        assertEqual(await page.inputValue("#input"), count === 2 ? "still typing" : "", "later typing survived");
        if (scenario === "sole") {
          await page.waitForFunction(() => launchSendStatus === "sent");
          await page.click("#set-btn");
          await page.click("#bug-btn");
          await page.fill("#bugdock-input", "Check my launch");
          await page.keyboard.press("Enter");
          await page.waitForFunction(() => window.__RICHOS_MOCK_BUG__.calls.some(c => c.cmd === "bug_report_write"));
          const content = await page.evaluate(() => window.__RICHOS_MOCK_BUG__.calls.find(c => c.cmd === "bug_report_write").screen.content);
          assert(content.split("\n").includes("[Launch send: sent]") && content.length <= 12000, "bounded launch outcome in private support snapshot");
        }
        assertEqual(errors, [], "no page errors");
        return "delivered to " + thread;
      } finally {
        await page.close();
      }
    });
  }

  await browser.close();
  process.exitCode = run.report() > 0 ? 1 : 0;
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
