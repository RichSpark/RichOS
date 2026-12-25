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
  const before = await target.boundingBox();
  await page.mouse.down();
  try {
    await redraw();
    assert(await target.evaluate(button => button === window.pressed), selector + " remains attached through release");
    assertEqual(await target.boundingBox(), before, selector + " stayed in place");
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
  async function check(name, test, preset = {}) {
    await run.check(name, async () => {
      const page = await browser.newPage({ reducedMotion: "reduce", viewport: { width: 1440, height: 900 } });
      try {
        page.setDefaultTimeout(5000);
        const errors = [];
        page.on("pageerror", error => errors.push(String(error)));
        await page.addInitScript(extra => { window.__RICHOS_MOCK_PRESET__ = { output: "round-17", ...extra }; }, preset);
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

  for (const [selector, action] of [[".yf-main", "open"], [".yf-finder", "reveal"]]) {
    await check("a user file survives the same turn redrawing during " + action, async page => {
      await page.evaluate(() => window.RichBriefOpenThread("acme"));
      await page.evaluate(() => window.__RICHOS_MOCK__.dropFiles([{name:"notes.txt",bytes:[65]}]));
      await page.waitForSelector(".attach-chip:not(.is-adding)");
      await page.focus("#input");
      await page.keyboard.press("Enter");
      await page.waitForSelector(".tl-user:not(.is-pending) .yf-main");
      await page.evaluate(() => {
        window.cardClickStates = [];
        window.addEventListener("click", event => {
          if (event.target.closest(".yf-item")) cardClickStates.push(document.querySelector(".yf-fact").textContent);
        });
      });
      await pressAcross(page, selector, async () => {
        await page.evaluate(() => {
          const turnId = document.querySelector(".yf-main").closest("[data-turn-id]").dataset.turnId;
          window.__RICHOS_MOCK__.emit("rich://activity-upserted", {
            turnId, threadId:activeThreadId, entityId:timelineModel.entityId,
            at:Date.now(), id:"upload-step", kind:"activity", summary:"Reading"
          });
        });
        await page.waitForFunction(() => timelineModel.items.has("upload-step"));
        await page.evaluate(() => new Promise(requestAnimationFrame));
      });
      if (action === "open") assertEqual(await page.evaluate(() => cardClickStates), ["Opening…"], "feedback at click");
      const calls = await page.evaluate(() => window.__RICHOS_MOCK__.attachCalls().filter(c => c.cmd === "user_file"));
      assertEqual(calls.map(c => [c.action,c.index,c.threadId]), [[action,0,"acme"]], "one action on the attached file");
      assert(!JSON.stringify(calls).includes("notes.txt"), "only IDs and index cross the bridge");
      await page.click("#set-btn");
      await page.click("#bug-btn");
      await page.fill("#bugdock-input", "Check the card");
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => window.__RICHOS_MOCK_BUG__.calls.some(c => c.cmd === "bug_report_write"));
      const screen = await page.evaluate(() => window.__RICHOS_MOCK_BUG__.calls.find(c => c.cmd === "bug_report_write").screen.content);
      assert(screen.includes("[Last attachment: " + action + " succeeded]") && !screen.includes("/mock/") && screen.length <= 12000,
        "bounded outcome in the report without attachment paths");
    });
  }
  await check("a step joins the reply while Open in Preview is pressed", async page => {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    const id = "rf_0a1b2c3d4e5f6071";
    const card = '.tl-rfile[data-file-id="' + id + '"]';
    await page.waitForSelector(card);
    await pressAcross(page, card + " .tl-rfile-open", async () => {
      await page.evaluate(card => {
        const turnId = document.querySelector(card).closest("[data-turn-id]").dataset.turnId;
        window.__RICHOS_MOCK__.emit("rich://activity-upserted", {
          turnId, threadId:activeThreadId, entityId:timelineModel.entityId,
          at:Date.now(), id:"file-step", kind:"activity", summary:"Reading"
        });
      }, card);
      await page.waitForFunction(() => timelineModel.items.has("file-step"));
      await page.evaluate(() => new Promise(requestAnimationFrame));
    });
    assertEqual(await page.evaluate(() => window.__RICHOS_MOCK__.richFileActions().map(a => [a.cmd,a.id])),
      [["rich_file_open",id]], "opened the right file exactly once");
  }, {richFiles:"round-36"});
  async function startReply(page) {
    await page.evaluate(() => {
      const api = window.__RICHOS_MOCK__;
      const turn = {threadId:activeThreadId, entityId:timelineModel.entityId, turnId:"live",
        at:Date.now(), startedAt:Date.now(), status:"working"};
      window.reply = {...turn, messageId:"reply", phase:"unknown", text:"One.\n\nTwo.\n\nThree.\n\nFour."};
      api.emit("rich://turn-started", turn);
      api.emit("rich://turn-status", turn);
      api.emit("rich://message-started", window.reply);
      api.emit("rich://message-delta", {...window.reply, textDelta:window.reply.text});
    });
    await page.waitForSelector("#turn-wait");
    await page.waitForFunction(() => document.getElementById("messages").innerText.includes("Four."));
  }
  async function mountQuestion(page, git, placement = "side") {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await startReply(page);
    if (!git) await page.evaluate(placement => {
      const question = {id:"when", text:"When?", state:"open", revision:0, free_answer:true,
        options:[{id:"today",label:"Today"},{id:"friday",label:"Friday"}], delivered:false};
      window.answers = [];
      const invoke = RichBridge.invoke.bind(RichBridge);
      RichBridge.invoke = async (cmd,args) => {
        if (cmd === "answer_question") {
          answers.push(args.answer);
          return {outcome:"accepted",question:{...question, state:"answered", waiting_for_turn:true,
            revision:answers.length, answer:{...args.answer,method:args.method,surface:"mac"}}};
        }
        return invoke(cmd,args);
      };
      window.__RICHOS_MOCK__.emit("rich://question-upserted", {...window.reply,
        id:"ask-when", turnId:placement === "inline" ? window.reply.turnId : "decision",
        kind:"question", question, createdAt:Date.now()});
    }, placement);
    await page.waitForSelector('#messages .question-card[data-state="open"]');
  }

  async function checkResult(page) {
    // No mouse movement or blur to rescue a blocked paint. Check both
    // the in-place prose path and a structural update on completion.
    const painted = await page.evaluate(async () => {
      const api = window.__RICHOS_MOCK__;
      const frames = async () => { await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame); };
      await frames();
      api.emit("rich://message-delta", {...window.reply,textDelta:" The team is saving."});
      await frames();
      const messages = document.getElementById("messages");
      const streamed = messages.innerText.includes("The team is saving.");
      const done = {...window.reply,status:"completed",text:"The team finished the update."};
      api.emit("rich://message-completed", done);
      api.emit("rich://turn-status", done);
      await frames();
      return [streamed, timelineModel.items.get("reply").text === done.text, messages.innerText.includes(done.text)];
    });
    assertEqual(painted, [true,true,true], "stream visible, final received and final visible without another click");
  }

  for (const placement of ["inline","side"]) {
    for (const mode of ["click","Return","change","delivered","lost receipt"]) {
      await check("late save after answer echo: " + placement + " " + mode, async page => {
        await mountQuestion(page, false, placement);
        const card = page.locator('[data-question-id="when"]');
        if (mode === "change") {
          await card.getByRole("button",{name:/Today/}).press("Enter");
          await card.getByRole("button",{name:"Change answer"}).press("Enter");
        }
        await page.evaluate(() => {
          window.senderCard = document.querySelector('[data-question-id="when"]');
          const invoke = RichBridge.invoke.bind(RichBridge);
          RichBridge.invoke = async (cmd,args) => {
            const result = await invoke(cmd,args);
            if (cmd !== "answer_question") return result;
            window.receipt = result;
            return new Promise((resolve,reject) => {
              window.confirmSave = lost => lost ? reject(new Error("Lost receipt")) : resolve(result);
            });
          };
        });
        const label = mode === "change" ? "Friday" : "Today";
        const button = card.getByRole("button",{name:new RegExp(label)});
        if (mode === "Return") await button.press("Enter");
        else await button.click();
        await page.waitForFunction(() => !!window.confirmSave);
        const observed = await page.evaluate(async ({label,mode}) => {
          const api = window.__RICHOS_MOCK__;
          const frames = async () => { await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame); };
          const item = timelineModel.items.get("ask-when");
          const question = structuredClone(receipt.question);
          if (mode === "delivered") question.delivered = true;
          api.emit("rich://question-upserted", {...item,question});
          await frames();
          const current = () => document.querySelector('[data-question-id="when"]');
          const replaced = !senderCard.isConnected;
          const echoed = !!current().querySelector(".ask-answer");
          confirmSave(mode === "lost receipt");
          await frames();
          const key = "richos-question-answer:when";
          return {replaced, echoed, cleared:!localStorage.getItem(key), answer:current().querySelector(".ask-answer")?.textContent.includes(label) || false,
            retry:current().innerText.includes("Retry saved answer"), state:current().dataset.state, sends:answers.length};
        }, {label,mode});
        assertEqual(observed, {replaced:true,echoed:true,cleared:true,answer:true,retry:false,state:"answered",sends:mode==="change"?2:1},
          "receipt reaches the current card");
        if (mode === "delivered") assert((await card.innerText()).includes("Rich has your answer"), "late receipt cannot undo delivery");
        await checkResult(page);
      });
    }
  }

  for (const failure of [false,true]) {
    await check("late save after a reply step" + (failure ? " retries the identical answer" : ""), async page => {
      await mountQuestion(page, false, "inline");
      await page.evaluate(() => {
        window.attempts = [];
        const invoke = RichBridge.invoke.bind(RichBridge);
        RichBridge.invoke = (cmd,args) => {
          if (cmd !== "answer_question") return invoke(cmd,args);
          attempts.push(structuredClone(args));
          if (attempts.length > 1) return invoke(cmd,args);
          return new Promise((resolve,reject) => {
            window.releaseAnswer = fail => fail ? reject(new Error("offline")) : resolve(invoke(cmd,args));
          });
        };
      });
      const card = page.locator('[data-question-id="when"]');
      const sender = await card.elementHandle();
      await card.getByRole("button",{name:/Today/}).click();
      await page.waitForFunction(() => !!window.releaseAnswer);
      await page.focus("#input");
      await page.evaluate(() => window.__RICHOS_MOCK__.emit("rich://activity-upserted",
        {...window.reply,id:"step",kind:"activity",summary:"Reading a file"}));
      await page.waitForFunction(node => !node.isConnected, sender);
      const retry = card.getByRole("button",{name:"Retry saved answer"});
      const earlyRetry = await retry.count();
      await page.evaluate(async fail => {
        releaseAnswer(fail);
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
      },failure);
      if (failure) {
        assert((await card.innerText()).includes("could not be confirmed"), "failure is visible on the replacement");
        await retry.click();
        assert(await page.evaluate(() => attempts.length===2 && JSON.stringify(attempts[0])===JSON.stringify(attempts[1])),
          "Retry uses the same submission ID and payload");
      }
      assertEqual([earlyRetry,await retry.count(),await card.locator(".ask-answer").count(),
        await page.evaluate(() => answers.length)], [0,0,1,1], "no premature Retry and exactly one confirmed answer");
      await checkResult(page);
    });
  }

  for (const mode of ["click","Return","failure"]) {
    await check("late save after a Git name card refresh: " + mode, async page => {
      await mountQuestion(page, true);
      await page.evaluate(() => {
        const invoke = RichBridge.invoke.bind(RichBridge);
        RichBridge.invoke = (cmd,args) => {
          if (cmd !== "git_name_save" && cmd !== "git_name_use_richos") return invoke(cmd,args);
          return new Promise((resolve,reject) => {
            window.releaseGit = fail => fail ? reject("offline") : resolve({});
          });
        };
      });
      const card = page.locator("#git-name-card");
      const sender = await card.elementHandle();
      if (mode === "click") await page.click("#git-name-skip");
      else {
        await page.fill("#git-name-email","dana@example.com");
        await page.keyboard.press("Enter");
      }
      await page.waitForFunction(() => !!window.releaseGit);
      await page.focus("#input");
      await page.evaluate(() => {
        const item = timelineModel.items.get("git-name");
        window.__RICHOS_MOCK__.emit("rich://git-name", structuredClone(item));
      });
      await page.waitForFunction(node => !node.isConnected, sender);
      const visible = await page.evaluate(async mode => {
        releaseGit(mode === "failure");
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
        const card = document.getElementById("git-name-card");
        return mode === "failure" ? card.querySelector("#git-name-save")?.textContent === "Try again" &&
          !card.querySelector("#git-name-save").disabled && !!card.querySelector(".tg-problem")
          : card.dataset.state === "answered" && card.innerText.includes(mode === "click" ? "RichOS" : "dana@example.com");
      },mode);
      assert(visible, "the current Git name card reflects the save result");
      assertEqual(await page.evaluate(() => document.activeElement.id), "input", "the late Git save leaves the composer focused");
      if (mode !== "failure") await checkResult(page);
    }, {gitName:"ask"});
  }

  for (const placement of ["inline", "side"]) {
    for (const mode of ["typing", "arrows", "Escape", "handoff"]) {
      await check(placement + " card keeps an answer edit through a step: " + mode, async page => {
        await mountQuestion(page, false, placement);
        const card = page.locator('[data-question-id="when"]');
        await card.getByRole("button", {name:/Today/}).press("Enter");
        await card.getByRole("button", {name:"Change answer"}).press("Enter");
        if (mode !== "arrows") {
          await card.getByRole("button", {name:"Other answer"}).press("Enter");
          await page.keyboard.type("Next Mon");
        }
        await page.evaluate(async () => {
          const api = window.__RICHOS_MOCK__;
          api.emit("rich://activity-upserted", {...window.reply,id:"step",kind:"activity",summary:"Reading"});
          // The bridge can echo the accepted answer after editing has begun.
          const item = timelineModel.items.get("ask-when");
          api.emit("rich://question-upserted", structuredClone(item));
          api.emit("rich://message-delta", {...window.reply,textDelta:" After the step."});
          await new Promise(requestAnimationFrame);
          await new Promise(requestAnimationFrame);
        });
        if (mode === "arrows") {
          await page.keyboard.press("ArrowDown");
          await page.keyboard.press("Enter");
          assertEqual(await page.evaluate(() => answers.map(a => a.option_ids)), [["today"],["friday"]], "changed the option");
        } else if (mode === "handoff") {
          await page.evaluate(() => {
            const item = timelineModel.items.get("ask-when");
            window.__RICHOS_MOCK__.emit("rich://question-upserted", {...item,
              question:{...item.question,handoff_started:true}});
          });
          await card.locator(".ask-answer").waitFor();
          assertEqual(await card.locator(".ask-link").count(), 0, "handoff closed the editor");
        } else {
          await page.keyboard.type("day");
          assertEqual(await card.locator("textarea").inputValue(), "Next Monday", "uninterrupted typing");
          if (mode === "Escape") {
            await page.keyboard.press("Escape");
            assert(await page.locator("#input").evaluate(el => document.activeElement === el), "left the editor");
          } else {
            await card.getByRole("button", {name:"Send answer"}).press("Enter");
            assertEqual(await page.evaluate(() => [answers[1]?.text, answers[1]?.expected_revision]),
              ["Next Monday", 1], "sent the revision");
          }
        }
        await page.waitForFunction(() => document.getElementById("messages").innerText.includes("After the step."));
        await checkResult(page);
      });
    }
  }

  // The pointer is already aimed when the reply grows, before mouse down.
  // A locator click would find the option again even if it moved off target.
  for (const [turn, arrival] of [
    ["earlier", "one step"], ["earlier", "one line"], ["earlier", "text"],
    ["earlier", "second question"], ["same", "second question"]
  ]) {
    await check("aimed answer stays put: " + turn + " turn, " + arrival, async page => {
      await page.evaluate(() => window.RichBriefOpenThread("acme"));
      await page.evaluate(turn => {
        const api = window.__RICHOS_MOCK__;
        const base = {threadId:activeThreadId, entityId:timelineModel.entityId, visibility:"ceo"};
        const start = Date.now() - 60000;
        function begin(turnId, at) {
          const status = {...base, turnId, at, startedAt:at, status:"working"};
          api.emit("rich://turn-started", status);
          api.emit("rich://turn-status", status);
        }
        function prose(turnId, messageId, at, seq, lines) {
          const message = {...base, turnId, messageId, seq, slot:"stream", createdAt:at, at, phase:"unknown"};
          api.emit("rich://message-started", message);
          api.emit("rich://message-delta", {...message, textDelta:lines});
          return message;
        }
        const question = {state:"open", revision:0, free_answer:true, delivered:false,
          options:["Today","Friday","Monday","Never"].map(label => ({id:label,label}))};
        window.ask = (id, turnId, text) => {
          // The bridge orders questions by creation time, even within a live turn.
          const at = Date.now();
          api.emit("rich://question-upserted", {...base, id, turnId, kind:"question",
            question:{...question,id,text}, sequence:at, createdAt:at});
        };
        window.answers = [];
        const invoke = RichBridge.invoke.bind(RichBridge);
        RichBridge.invoke = async (cmd, args) => {
          if (cmd !== "answer_question") return invoke(cmd,args);
          const id = args.answer.question_id;
          answers.push([id, ...args.answer.option_ids]);
          return {outcome:"accepted",question:{...question,id,state:"answered",revision:1,
            answer:{...args.answer,method:args.method,surface:"mac"}}};
        };
        begin("t1", start);
        prose("t1", "m1", start, 0, "Line 0.\n\nLine 1.\n\nLine 2.\n\nLine 3.");
        const lines = "Line 0.\n\nLine 1.\n\nLine 2.";
        if (turn === "earlier") {
          ask("when", "t1", "When?");
          const at = Date.now();
          api.emit("rich://turn-status", {...base,turnId:"t1",at,startedAt:start,endedAt:at,
            activeMs:at-start,status:"completed"});
          begin("t2", at);
          window.live = prose("t2", "m2", at, 0, lines);
        } else {
          window.live = prose("t1", "m2", start, 1, lines);
          ask("when", "t1", "When?");
        }
      }, turn);
      const today = page.locator('[data-question-id="when"] .question-option').first();
      await today.waitFor();
      await page.waitForFunction(() => followBottom && atBottom() && !renderPending && !proseFlushPending);
      const box = await today.boundingBox();
      await page.mouse.move(box.x + 80, box.y + box.height / 2);
      await page.waitForFunction(() => document.querySelector('[data-question-id="when"] .question-option').matches(":hover"));
      const before = await today.boundingBox();
      const received = await page.evaluate(async arrival => {
        const api = window.__RICHOS_MOCK__;
        if (arrival === "one step") {
          api.emit("rich://activity-upserted", {...live,at:Date.now(),id:"step",kind:"activity",
            summary:"Reading a file",sequence:5});
        } else if (arrival === "second question") {
          ask("who", live.turnId, "Who?");
        } else {
          const textDelta = arrival === "one line" ? "\n\nMore words." : "\n\nMore words.\n\nAnd more.";
          api.emit("rich://message-delta", {...live,textDelta});
        }
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
        if (arrival === "one step") return timelineModel.items.has("step");
        if (arrival === "second question") return timelineModel.items.has("who");
        return timelineModel.items.get("m2").text.endsWith(arrival === "one line" ? "More words." : "And more.");
      }, arrival);
      assert(received, "the update reached the timeline");
      const after = await today.boundingBox();
      await page.mouse.down();
      await page.mouse.up();
      assertEqual([after.x - before.x, after.y - before.y, await page.evaluate(() => answers)],
        [0, 0, [["when", "Today"]]], "option moved 0 px and the click answered the intended question once");
      if (arrival === "second question") await page.waitForSelector('[data-question-id="who"]');
    });
  }

  for (const git of [true,false]) {
    for (const mode of ["click","Return","non-pointer activation"]) {
      await check((git ? "Git name" : "inline question") + " releases the result after " + mode, async page => {
        await mountQuestion(page, git);
        const action = page.locator("#messages .question-card").getByRole("button",
          {name:git ? /Use .*RichOS.* instead/ : /Today/});
        if (mode === "click") await action.click();
        else if (mode === "Return") {
          if (git) {
            await page.fill("#git-name-email","dana@example.com");
            await page.keyboard.press("Enter");
          } else await action.press("Enter");
        } else {
          // DOM activation without a mouse sequence, as for an accessibility press.
          await action.evaluate(button => { button.focus(); button.click(); });
        }
        await page.waitForSelector('#messages .question-card[data-state="answered"]');
        if (git) assertEqual(await page.evaluate(() => document.activeElement.id), "git-name-change");
        else await page.focus("#messages .ask-state button");
        await checkResult(page);
      }, git ? {gitName:"ask"} : {});
    }
    await check((git ? "Git name" : "inline question") + " keeps a draft until answered elsewhere", async page => {
      await mountQuestion(page, git);
      if (!git) await page.click("#messages .ask-foot .ask-link");
      const field = page.locator(git ? "#git-name-email" : "#messages .ask-other textarea");
      await field.fill("Unfinished");
      const before = await field.elementHandle();
      await page.evaluate(async git => {
        const api = window.__RICHOS_MOCK__;
        api.emit("rich://message-delta", {...window.reply,textDelta:" While typing."});
        if (!git) {
          // Another question in the same turn must not evict the draft.
          const item = timelineModel.items.get("ask-when");
          api.emit("rich://question-upserted", {...item,id:"second",question:{...item.question,
            id:"second",text:"Who?",state:"withdrawn"}});
        }
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
      },git);
      assert(await before.evaluate(el => el === document.activeElement && el.value === "Unfinished"), "draft and focus kept");
      await page.evaluate(git => {
        const api = window.__RICHOS_MOCK__;
        if (git) return RichBridge.invoke("git_name_use_richos",{});
        const item = timelineModel.items.get("ask-when");
        api.emit("rich://question-upserted",{...item,question:{...item.question,state:"answered",revision:1,
          answer:{method:"phone_tap",surface:"phone",option_ids:["today"],text:""}}});
      },git);
      // No fresh event should be needed to drain the blocked paint.
      await page.waitForSelector('#messages .question-card[data-state="answered"]');
      await page.waitForFunction(() => document.getElementById("messages").innerText.includes("While typing."));
      await checkResult(page);
    }, git ? {gitName:"ask"} : {});
  }
  await check("a reply ends with the waiting band above the composer", async page => {
    await page.setViewportSize({width:1440, height:800});
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    const id = "rf_0a1b2c3d4e5f6071";
    const card = '.tl-rfile[data-file-id="' + id + '"]';
    await page.waitForSelector(card);
    await startReply(page);
    await pressAcross(page, card + " .tl-rfile-main", async () => {
      await page.evaluate(() => {
        const api = window.__RICHOS_MOCK__;
        const done = {...window.reply, status:"completed"};
        api.emit("rich://message-completed", done);
        api.emit("rich://turn-status", done);
        api.emit("rich://turn-completed", done);
      });
      await page.waitForFunction(() => !timelineModel.items.has("reply"));
      await page.evaluate(() => new Promise(requestAnimationFrame));
      assert(await page.isVisible("#turn-wait"), "band retained through release");
    });
    assertEqual(await page.evaluate(() => window.__RICHOS_MOCK__.richFileActions().map(a => [a.cmd,a.id])),
      [["rich_file_open",id]], "opened the right file exactly once");
    await page.waitForSelector("#turn-wait", {state:"detached"});
  }, {richFiles:"round-36"});
  await check("New chat as the answer changes to Working", async (page) => {
    const company = '.nav-group--entity[data-entity="harbor"]';
    await page.hover(company + " .nav-group-head");
    await pressAcross(page, company + " .nav-group-add", () => working(page));
    assert(await page.locator(company + " .is-draft").isVisible(), "composer is on the new chat");
  });
  for (const mode of ["pinned", "technical"]) {
    for (const start of [true, false]) {
      for (const kind of ["plus", "chat"]) {
        await check(mode + " above " + kind + (start ? " starts" : " stops") + " Working", async page => {
          const target = kind === "plus" ? '.nav-group--entity[data-entity="harbor"] .nav-group-add'
            : '#rail-nav .nav-group--entity [data-thread-id="ecs"]';
          const update = on => page.evaluate(({mode, on}) => {
            const row = threadRow("acme");
            row.pinned = mode === "pinned";
            row.chat = on ? { working_since: Date.now(), technical: !row.pinned, detail: "Team" } : {};
            renderRail();
          }, {mode, on});
          await update(!start);
          await pressAcross(page, target, () => update(start));
          await page.waitForFunction(on => !!document.querySelector('#rail-nav [data-thread-id="acme"] .chat-word') === on, start);
          await page.waitForSelector(kind === "plus" ? ".is-draft" : target + '[aria-current="true"]');
        });
      }
    }
  }
  await check("a new attention group above the overview list", async page => {
    await page.click("#nav-label-northwind");
    await pressAcross(page, '#entity-view-thread-list [data-thread-id="acme"]', () => page.evaluate(() => {
      threadRow("acme").chat = { question_count: 1 };
      renderEntityRows();
    }));
    await page.waitForSelector('#rail-nav [data-thread-id="acme"][aria-current="true"]');
  });
  async function openBrief(page) {
    await page.evaluate(() => {
      const api = window.RichBridge, invoke = api.invoke.bind(api);
      const row = { id:"weekly", title:"Weekly", companyId:"a", companyName:"Able", startsAt:1800000000000,
        endsAt:1800000900000, recordings:1, ready:true };
      api.invoke = async (cmd, args) => {
        if (cmd === "call_history_rows") return {rows:[row], companies:[{id:"a",name:"Able"}]};
        if (cmd === "call_history_search") return {rows:[row]};
        if (cmd === "call_history_notes") return window.notes || "Confirmed " + args.call;
        if (cmd === "call_filing_state") return {multi:true, calls:[], companies:[{id:"a",name:"Able"}]};
        return invoke(cmd, args);
      };
    });
    await page.click("#nr-brief");
    await page.waitForSelector('[data-cc-row="weekly"]');
  }
  await check("a finding clears before another company's chat has finished opening", async page => {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await page.evaluate(async () => {
      const bridge = window.RichBridge, invoke = bridge.invoke.bind(bridge);
      const switching = new Promise(resolve => { window.finishSwitch = resolve; });
      bridge.invoke = async (cmd, args) => {
        if (cmd === "switch_thread") await switching;
        if (cmd === "meeting_check") {
          if (args.thread !== "acme") throw Error("Not yet active");
          if (args.action === "list") return [{id:"finding", found:true}];
          if (args.action === "review") return {summary:"Acme terms", coverage:"",
            invite:{title:"Renewal",start:Date.now(),people:[]},
            evidence:{source:"brief-live call 00:11",words:"Terms",meeting:"Renewal"}};
        }
        return invoke(cmd, args);
      };
      await window.RichMeetingNotes.refreshChecks(true);
    });
    await page.click('#meeting-checks button:text-is("Review finding")');
    await page.waitForSelector("#meeting-checks strong");
    await page.evaluate(() => window.RichMeetingNotes.refreshChecks(true));
    assertEqual(await page.textContent("#meeting-checks strong"), "Acme terms", "same chat keeps the open finding");
    await page.click('#rail-nav .nav-group--entity [data-thread-id="ecs"]');
    try {
      await page.waitForFunction(() => activeThreadId === "ecs" && mainView === "opening");
      assert(await page.locator("#meeting-checks").evaluate(h => h.hidden && !h.childElementCount),
        "old company finding removed during activation");
    } finally { await page.evaluate(() => window.finishSwitch()); }
    await page.waitForFunction(() => mainView === "conversation" && activeThreadId === "ecs");
  }, {meetingNotes:{}});
  await check("dragging from beside Rich is working into the reply keeps it streaming", async page => {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await startReply(page);
    await page.waitForSelector('.wait-head:text-is("Rich is working")');
    const strip = await page.evaluate(() => {
      const zone = document.getElementById("composer-zone").getBoundingClientRect();
      const band = document.getElementById("turn-wait").getBoundingClientRect();
      const x = (zone.left + band.left) / 2, y = band.top + band.height / 2;
      return {x, y, hit:document.elementFromPoint(x,y).id};
    });
    assertEqual(strip.hit, "composer-zone", "press directly on the empty strip");
    const text = await page.locator("#messages .tl-prose").filter({hasText:"Four."}).last().boundingBox();
    let streamed;
    await page.mouse.move(strip.x, strip.y);
    await page.mouse.down();
    try {
      await page.mouse.move(text.x + 10, text.y + 10, {steps:8});
      streamed = await page.evaluate(async () => {
        window.__RICHOS_MOCK__.emit("rich://message-delta", {...window.reply, textDelta:" Five."});
        // Let the scheduled prose paint and any fallback full paint run.
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
        return [timelineModel.items.get("reply").text.includes("Five."),
          document.getElementById("messages").innerText.includes("Five.")];
      });
    } finally { await page.mouse.up(); }
    await page.waitForFunction(() => document.getElementById("messages").innerText.includes("Five."));
    assertEqual(streamed, [true,true], "delta received and painted before release");
  });
  await check("the waiting band's call list button still owns its press", async page => {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    await startReply(page);
    await page.evaluate(() => {
      callQuestions.set(activeThreadId, {thread:activeThreadId, company:threadRow(activeThreadId).entity_id,
        pending:true, started:Date.now()-21000, query:"Weekly"});
      renderWaitBand();
    });
    await pressAcross(page, "#turn-wait .cc-open-related", () => page.evaluate(() => {
      currentCallQuestion().started = Date.now();
      renderWaitBand();
    }));
  }, {meetingNotes:{}});
  await check("selection, scrolling and divider drags allow stream and header paints", async page => {
    await page.evaluate(() => window.RichBriefOpenThread("acme"));
    const held = [];
    async function paint(label) {
      held.push(await page.evaluate(label => {
        const turn = {threadId:activeThreadId, entityId:timelineModel.entityId, turnId:"stream",
          at:Date.now(), startedAt:Date.now(), status:"working"};
        const message = {...turn, messageId:"answer", phase:"unknown", textDelta:label};
        const api = window.__RICHOS_MOCK__;
        api.emit("rich://turn-status", turn);
        api.emit("rich://message-started", message);
        api.emit("rich://message-delta", message);
        flushRender();
        threadRow(activeThreadId).display_title = label;
        renderScopeHeader();
        return [document.getElementById("messages").innerText.includes(label),
          document.getElementById("scope-thread").textContent === label];
      }, label));
    }
    // WebKit may draw a native scrollbar outside the DOM. Target its scroll
    // container directly, then drive the actual dividers with the mouse.
    for (const selector of ["#messages .tl-prose", "#conversation"]) {
      const target = page.locator(selector).first();
      const pointer = type => target.dispatchEvent(type, {pointerId:12, isPrimary:true, pointerType:"mouse", buttons:type === "pointerdown" ? 1 : 0});
      await pointer("pointerdown");
      try { await paint(selector === "#conversation" ? "Scrolling" : "Selecting"); }
      finally { await pointer("pointerup"); }
    }
    for (const selector of ["#rail-resizer", "#op-resizer"]) {
      if (selector === "#op-resizer") await page.click("#out-top");
      await page.hover(selector);
      await page.mouse.down();
      try {
        const r = await page.locator(selector).boundingBox();
        await page.mouse.move(r.x + (selector === "#op-resizer" ? -30 : 30), r.y + r.height/2);
        await paint(selector === "#op-resizer" ? "Output drag" : "Sidebar drag");
      } finally { await page.mouse.up(); }
    }
    assertEqual(held, Array(4).fill([true,true]), "stream and header updated before each release");
  });
  await check("filing and meeting state both repaint after one press", async page => {
    await openBrief(page);
    await page.click('[data-cc-row="weekly"]');
    const notes = page.locator(".cc-sheet .tl-prose");
    await notes.filter({hasText:"Confirmed weekly"}).waitFor();
    await page.hover(".cc-transcript");
    await page.mouse.down();
    try {
      await page.evaluate(async () => {
        window.notes = "Revised weekly";
        const state = await window.RichBridge.invoke("meeting_state");
        window.__RICHOS_MOCK__.callFiled("weekly");
        window.__RICHOS_MOCK__.emit("meeting-state", {...state, available:true, paused:true});
      });
      assertEqual(await notes.innerText(), "Confirmed weekly", "no replacement during press");
      await page.mouse.move(1,1);
    } finally { await page.mouse.up(); }
    await page.waitForFunction(() => !document.getElementById("mn-paused-chip").hidden);
    assertEqual(await notes.innerText(), "Revised weekly", "filing refresh also ran");
  }, {meetingNotes:{}});
  await check("RichBrief keeps call, search and filter controls on a chat refresh", async page => {
    await openBrief(page);
    const call = '[data-cc-row="weekly"]';
    await page.waitForSelector(call);
    const refresh = () => page.evaluate(async () => {
      window.__RICHOS_MOCK__.emit("rich://chat-list-changed", null);
      await new Promise(requestAnimationFrame);
    });
    await page.focus(".cc-filter");
    await page.evaluate(() => { window.beforeRefresh = [...document.querySelectorAll(".cc-filter,#cc-query,[data-cc-row]")]; });
    await refresh();
    assert(await page.evaluate(() => window.beforeRefresh.every(n => n.isConnected)), "refresh retained the list controls");
    await pressAcross(page, '.cc-filter:text-is("Able")', refresh);
    await pressAcross(page, "#cc-query", refresh);
    await page.fill("#cc-query", "Weekly");
    await page.waitForSelector(".cc-res");
    await page.focus(call);
    await page.evaluate(async () => {
      window.priorCall = document.activeElement;
      await window.RichCallFiling.loadHistory();
    });
    await page.waitForSelector(".cc-res");
    assert(await page.evaluate(() => window.priorCall === document.activeElement && window.priorCall.isConnected),
      "a background search refresh retained the focused result");
    await pressAcross(page, ".cc-clear", refresh);
    await pressAcross(page, call, refresh);
    await page.locator(".cc-sheet .tl-prose").filter({hasText:"Confirmed weekly"}).waitFor();
  }, {meetingNotes:{}});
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
    await page.evaluate(() => window.dispatchEvent(new Event("resize")));
    await reload();
    assert(await page.locator("#op-menu").evaluate(menu => menu.contains(document.activeElement)), "menu retained focus");
    await page.keyboard.press("Escape");
    assert(await page.locator(more).evaluate(b => b === document.activeElement), "Escape returns to file action");
  });
  const checkedAt = Date.now();
  const windows = [
    { id: "five_hour", label: "Five-hour", usedPercent: 10, resetsAt: checkedAt + 7200000, durationMs: 18000000 },
    { id: "seven_day", label: "Weekly", usedPercent: 20, resetsAt: checkedAt + 86400000, durationMs: 604800000 },
  ];
  const quota = { state: "fresh", checkedAt, windows, accounts: [
    { id: "1", label: "Home", inUse: true, checkedAt, windows },
    { id: "2", label: "Work", inUse: false, checkedAt, windows },
  ] };
  await check("Accounts refresh keeps the action on the correct card", async page => {
    await page.evaluate(() => window.RichAccounts.open());
    const remove = '.acc-card button[data-act="remove"][data-id="2"]';
    await page.waitForSelector(remove);
    await pressAcross(page, remove, () => page.evaluate(async () => {
      const bridge = window.RichBridge;
      const invoke = bridge.invoke.bind(bridge);
      bridge.invoke = async (cmd, args) => {
        const value = await invoke(cmd, args);
        if (cmd === "claude_quota") value.accounts.find(a => a.id === "2").label = "Revised";
        return value;
      };
      await window.RichAccounts.refresh();
    }));
    assertEqual(await page.textContent("#acc-remove-yes"), "Remove Revised", "current account label");
    await page.click("#acc-remove-no");
    assert(await page.locator(remove).evaluate(b => b === document.activeElement), "focus returned to the action");
  }, { quota });
  await check("Usage account actions survive the one-second timer", async page => {
    await page.click("#set-btn");
    await page.click("#set-techy");
    if (await page.isVisible("#techy-scope")) await page.click("#techy-scope-confirm");
    if (!await page.isVisible("#set-menu")) await page.click("#set-btn");
    await page.clock.install();
    await page.click("#set-quota-open");
    const remove = '.quota-lane[data-id="2"] .quota-lane-remove';
    await page.waitForSelector(remove);
    await page.clock.pauseAt(await page.evaluate(() => Date.now() + 1000));
    const tick = () => page.clock.runFor(1000);
    await pressAcross(page, remove, tick);
    await tick();
    assert(await page.locator("#quota-remove-yes").evaluate(b => b === document.activeElement),
      "timer kept focus on the confirmation");
    await pressAcross(page, "#quota-remove-no", tick);
    await tick();
    assertEqual(await page.locator(".quota-lane").count(), 2, "Keep it retained both accounts");
    assert(await page.locator(remove).evaluate(b => b === document.activeElement),
      "timer kept focus on the right account");
  }, { quota });
  await browser.close();
  if (run.report()) process.exitCode = 1;
}

run().catch((error) => { console.error(error); process.exitCode = 1; });
