"use strict";
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const fake = {};
function element() {
  const children = [];
  let text = "";
  return {
    setAttribute() {},
    appendChild(n) { children.push(n); return n; },
    set textContent(s) { children.length = 0; text = s; },
    get textContent() { return text + children.map(n => n.textContent).join(""); }
  };
}
vm.runInNewContext(fs.readFileSync(require("node:path").join(__dirname,"../vision-guide.js"), "utf8"), { window: fake, document: { createElement: element } });
const { place, find, position } = fake.RichVisionGuide;
function box(left, top, width, height) {
  return { left, top, width, height, right: left + width, bottom: top + height };
}

// What a person sees after one press on Show me: the boxes of the ring, the eye and the note,
// and every word or control of that panel each of the last two lies on.
function shownBy([id, [panel, selector]]) {
  return (async () => {
    window.RichSettings.close(false);
    window.RichDictation?.closeGuide();
    const lane = document.createElement("div");
    lane.style.cssText = "position:fixed;left:40px;bottom:90px";
    document.body.appendChild(lane);
    window.RichVisionGuide.offer(lane, [{ kind: "activity", showControl: { id, panel, selector } }], null);
    const press = lane.querySelector("button");
    if (!press || press.hidden) { lane.remove(); return null; }
    press.click();
    const frame = () => new Promise(requestAnimationFrame);
    await new Promise(done => setTimeout(done, 120));
    if (panel === "settings") {
      // A row above that fills in a moment after the panel opened.
      const late = document.createElement("div");
      late.style.height = "420px";
      for (const col of document.querySelectorAll("#set-menu .sm-col")) col.prepend(late.cloneNode());
      for (let i = 0; i < 4; i++) await frame();
      for (const col of document.querySelectorAll("#set-menu .sm-col")) col.firstChild.remove();
    }
    for (let i = 0; i < 5; i++) await frame();
    lane.remove();
    const layer = document.querySelector(".vision-layer");
    if (!layer) return { gone: true };
    const drawn = name => {
      const n = layer.querySelector(name);
      return n.hidden || !n.getClientRects().length ? null : n.getBoundingClientRect().toJSON();
    };
    const target = [...document.querySelectorAll(selector)].find(n => n.getClientRects().length);
    const sheet = target.closest("#set-menu, .dict-body, #stage-header");
    const view = sheet.getBoundingClientRect(), foot = sheet.querySelector(".sm-foot");
    const under = box => {
      const met = new Set();
      const add = (n, rects) => {
        const floor = foot && !foot.contains(n) ? foot.getBoundingClientRect().top : view.bottom;
        for (const r of rects) if (r.width && r.top < floor && r.bottom > view.top && r.left < box.right && r.right > box.left &&
            r.top < box.bottom && r.bottom > box.top) met.add(n.id || n.textContent.trim().slice(0, 40));
      };
      const walk = document.createTreeWalker(sheet, NodeFilter.SHOW_TEXT);
      for (let n = walk.nextNode(); n; n = walk.nextNode()) {
        if (!n.textContent.trim() || !n.parentElement.checkVisibility({ visibilityProperty: true })) continue;
        const range = document.createRange();
        range.selectNodeContents(n);
        add(n, range.getClientRects());
      }
      for (const n of sheet.querySelectorAll("button, input, select")) {
        if (n !== target && !n.contains(target) && !target.contains(n)) add(n, n.getClientRects());
      }
      return [...met];
    };
    const ring = drawn(".vision-mark"), eye = drawn(".vision-tip"), note = drawn(".vision-note");
    if (!ring || !eye) return { away: layer.querySelector(".vision-note").innerText };
    const y = eye.top + eye.height / 2;
    const reach = Math.min(...[eye.left, eye.right].map(x => Math.hypot(
      Math.max(ring.left - x, 0, x - ring.right), Math.max(ring.top - y, 0, y - ring.bottom))));
    // The window's header is never covered, whatever else has to give.
    const header = document.getElementById("stage-header");
    const onHeader = box => !header.contains(target) && box.top < header.getBoundingClientRect().bottom && box.right > header.getBoundingClientRect().left ? ["header"] : [];
    return { eyeOn: [...under(eye), ...onHeader(eye)], noteOn: [...under(note), ...onHeader(note)], joined: reach <= 6 || !!drawn(".vision-line"),
      noteOnMark: note.left < ring.right && note.right > ring.left && note.top < ring.bottom && note.bottom > ring.top };
  })();
}

// A page of small print is sent with a question about two things in it and one that is not there.
function sendMarked({ steps, asked, pitch = 26, retina = 2 } = {}) {
  const paper = document.createElement("canvas");
  // A picture of a window on a Retina display has twice the pixels.
  paper.width = 1440 * retina;
  paper.height = 1000 * retina;
  const pen = paper.getContext("2d");
  pen.scale(retina, retina);
  window.markRetina = retina;
  pen.fillStyle = "#fff";
  pen.fillRect(0, 0, 1440, 1000);
  pen.fillStyle = "#111";
  pen.font = "16px Georgia";
  const boxes = {};
  const wanted = asked || ["A bill paid late carries interest at 1.5% a month", "Download a copy", "Late fee"];
  for (let i = 0; i < 26; i++) {
    const words = i === 8 ? "Each bill is due within 30 days. A bill paid late carries interest at 1.5% a month on the sum, counted from the day after it was due and until it is paid."
      : i === 16 ? "Print    Download a copy    Request changes    Sign" : "Every order placed under these terms is subject to them, unless both sides agree otherwise in writing.";
    const y = 60 + i * pitch;
    pen.fillText(words, 260, y);
    // Text recognition gives a box much taller than the letters.
    for (const phrase of wanted) {
      const at = words.indexOf(phrase);
      if (at < 0) continue;
      const left = 260 + pen.measureText(words.slice(0, at)).width;
      boxes[phrase] = [left / 1440, (y - 22) / 1000, pen.measureText(phrase).width / 1440, 34 / 1000];
    }
  }
  window.markPen = pen;
  window.markBoxes = boxes;
  const picture = paper.toDataURL("image/png").split(",")[1];
  const bridge = window.RichBridge;
  window.RichBridge = Object.assign(Object.create(bridge), { async invoke(name, args) {
    if (name !== "capture_mark") return bridge.invoke(name, args);
    await new Promise(done => setTimeout(done, 150));
    if (!boxes[args.line]) throw "not found";
    return { picture, mime: "image/png", boxes: [boxes[args.line]] };
  } });
  const { threadId, entityId } = timelineModel;
  const base = { entityId, threadId, turnId: "marked", bindingRevision: timelineModel.bindingRevision ?? 1, createdAt: Date.now(), visibility: "ceo" };
  const items = [
    { ...base, id: "marked:asked", sequence: null, slot: "prompt", kind: "user_message", text: "Where does it say what happens if we pay late, where can I download it and is there a late fee?", attachments: [] },
    { ...base, id: "marked:first", sequence: -1, slot: "stream", kind: "rich_message", closed: true, text: "Let me find both on the page." },
    ...wanted.map((line, i) => ({ ...base, id: "marked:" + i, sequence: i, slot: "stream", kind: "activity",
      label: "", state: "completed", showControl: { id: "capture", panel: "capture", selector: "", line, ...(steps ? { steps } : {}) } })),
    { ...base, id: "marked:answer", sequence: 5, slot: "stream", kind: "rich_message", closed: true,
      text: "Both are on the page you sent.\n\n- **Late payment:** in the middle of the page. A bill paid late carries interest at 1.5% a month on the sum.\n- **Download:** the second item in the row below it." },
    { ...base, id: "marked:done", sequence: null, slot: "terminal", kind: "work_duration", state: "completed", startedAt: Date.now() - 9000, activeMs: 9000 }
  ];
  scrollToBottom();
  window.RichTimeline.applySnapshot(timelineModel, { entityId, threadId, bindingRevision: base.bindingRevision, items: [...timelineModel.items.values(), ...items] });
  scrollToBottom();
  scheduleRender();
}

// Where a phrase stands among close and wide lines, in several fonts and sizes.
function findLetters() {
  const lost = [];
  for (const font of ["Georgia", "Helvetica", "Courier New"]) for (const size of [14, 32, 60]) for (const pitch of [1, 1.2, 2]) for (const high of [1.1, 2]) {
    for (const phrase of ["Harbor Print will deliver all copies no later than March 12, 2027.", "Download PDF"]) {
      const paper = document.createElement("canvas");
      paper.width = size * 48;
      paper.height = Math.ceil(size * pitch * 5 + 20);
      const pen = paper.getContext("2d");
      pen.fillStyle = "#fff";
      pen.fillRect(0, 0, paper.width, paper.height);
      pen.fillStyle = "#111";
      pen.font = size + "px '" + font + "'";
      const stand = Math.round(size * pitch * 3);
      for (let i = 1; i < 6; i++) pen.fillText(i === 3 ? phrase : "Every order placed by them, quietly judged under these terms", 10, Math.round(size * pitch * i));
      const top = stand - size * (.33 + high / 2);
      const { tall, base } = window.RichVisionGuide.lettersIn(Object.assign(paper, { naturalWidth: paper.width, naturalHeight: paper.height }),
        [10 / paper.width, top / paper.height, pen.measureText(phrase).width / paper.width, size * high / paper.height]);
      const end = (top + size * high * base - stand) / size;
      if (end < -.12 || end > .38 || tall < size * .5 || tall > size * 1.5) lost.push([font, size, pitch, high, phrase, tall / size, end].join(" "));
    }
  }
  return lost;
}

function readMarks() {
  const view = conversationEl.getBoundingClientRect();
  const lines = Object.keys(window.markBoxes);
  const frames = [...document.querySelectorAll(".vision-copy-frame")].map((frame, i) => {
    const crop = frame.querySelector(".vision-copy-crop").getBoundingClientRect(), img = frame.querySelector("img").getBoundingClientRect();
    const zoom = img.width / 1440;
    // Any letter of the picture under this box?
    const meets = box => {
      const k = window.markRetina, x = Math.ceil((box.left - img.left) / zoom * k), y = Math.ceil((box.top - img.top) / zoom * k);
      const data = window.markPen.getImageData(x, y, Math.max(1, Math.floor(box.width / zoom * k)), Math.max(1, Math.floor(box.height / zoom * k))).data;
      return data.some((v, i) => i % 4 === 0 && v < 128);
    };
    const drawn = frame.querySelector(".vision-copy-line"), line = drawn.getBoundingClientRect();
    // The line may leave letters out. Only what is painted counts.
    const painted = [...drawn.style.background.matchAll(/rgb\([^)]*\) ([\d.]+)px, rgb\([^)]*\) ([\d.]+)px/g)].map(([, a, z]) => [+a, +z]);
    const clear = painted.every(([a, z]) => !meets({ left: line.left + a, top: line.top, width: z - a, height: line.height }));
    const own = window.markBoxes[lines[Math.min(i, lines.length - 1)]], base = img.top + (own[1] * 1000 + 22) * zoom;
    const svg = frame.querySelector(".vision-tip svg");
    const eye = svg && frame.querySelector(".vision-tip").getBoundingClientRect();
    const join = frame.querySelector(".vision-copy-join");
    const reach = eye && Math.min(...[eye.left, eye.right].map(x => Math.hypot(Math.max(line.left - x, 0, x - line.right),
      Math.max(line.top - eye.top - eye.height / 2, 0, eye.top + eye.height / 2 - line.bottom))));
    return { text: 16 * zoom, lineUnder: clear && painted.reduce((sum, [a, z]) => sum + z - a, 0) > line.width / 2 && line.top >= base - 1 && line.bottom <= base + 11 * zoom && line.right <= crop.right,
      eyeFree: eye && (eye.left >= crop.right || eye.right <= crop.left || !meets(eye)) && eye.right <= view.right, eyeJoined: eye && (reach <= 8 || !join.hidden) };
  });
  const answer = document.querySelector(".tl-turn:last-of-type .tl-prose").getBoundingClientRect();
  return { frames, words: Math.round(answer.top - view.top), said: document.querySelector(".vision-copy").textContent };
}

async function main() {
  const { createRun, loadPlaywright, leaveHome, UI_DIR } = require("./lib/harness");
  const run = createRun("Show me on a RichScribe switch");
  await run.check("Stop survives a turn repaint and needs no live model response", async () => {
    const calls = [];
    let abort;
    fake.RichBridge = { invoke(name) {
      calls.push(name);
      if (name === "vision_chart") return new Promise((resolve, reject) => { abort = reject; });
      abort("Stopped");
      return Promise.resolve(true);
    }};
    function render() {
      const nodes = {};
      fake.RichVisionGuide.offer({appendChild(node) { nodes[node.textContent] = node; }},
        [{kind:"activity",showControl:{panel:"chart"}}], {threadId:"thread",turnId:"offer"});
      return nodes;
    }
    const first = render();
    assert.equal(first.Stop.hidden, true);
    const pending = first["Choose chart"].onclick();
    const next = render();
    assert.equal(next.Stop.hidden, false);
    await next.Stop.onclick();
    await pending;
    assert.deepEqual(calls, ["vision_chart","vision_stop"]);
    assert.equal(next.Stop.hidden, true);
    assert.equal(next["Open draft"].hidden, true);
    fake.RichVisionGuide.restore("thread", [{ chartTurn:"offer", turnRef:"ledger:thread:offer",
      state:"interrupted", detail:"Generic recovery" }]);
    assert.match(next[""].textContent, /Stopped.*Nothing continues/);
    assert.equal(next["Choose chart"].hidden, true);
  });
  await run.check("a refused reveal keeps the receipt and retries only Open draft", async () => {
    const calls = [];
    let raised = false;
    fake.RichBridge = { async invoke(name) {
      calls.push(name);
      return name === "vision_chart" ? {series:"North",period:"Q4",line:"North: USD 25",displayed:"USD 25",site:"sales.example.org"} : raised;
    }};
    function render(turnId) {
      const nodes = {};
      fake.RichVisionGuide.offer({appendChild(node) { nodes[node.textContent] = node; }},
        [{kind:"activity",showControl:{panel:"chart"}}], {threadId:"thread",turnId});
      return nodes;
    }
    const first = render("draft1");
    await first["Choose chart"].onclick();
    await first["Open draft"].onclick();
    const next = render("draft1");
    assert.equal(next["Open draft"].hidden, false);
    assert.equal(next["Open draft"].disabled, false);
    assert.match(next[""].textContent, /North.*USD 25.*bring that draft forward/s);
    raised = true;
    await next["Open draft"].onclick();
    assert.match(next[""].textContent, /PeriodQ4Amount25CurrencyUSDSource.*sales.example.org/);
    assert.doesNotMatch(next[""].textContent, /bring that draft forward/);
    assert.deepEqual(calls, ["vision_chart","vision_open_draft","vision_open_draft"]);
    fake.RichBridge.invoke = async () => ({series:"Acquisitions by year",period:"2013",
      line:null,displayed:"25",site:"sales.example.org"});
    const latest = render("draft2");
    await latest["Choose chart"].onclick();
    assert.equal(next["Open draft"].hidden, true);
    assert.equal(latest["Open draft"].hidden, false);
    assert.match(latest[""].textContent, /Acquisitions by year for 2013: 25\./);
    assert.doesNotMatch(latest[""].textContent, /Currency|Not shown|The tooltip reads/);
    assert.match(latest[""].textContent, /I checked the figure on the tooltip and read back the new draft/);
    for (const [displayed, amount, currency] of [
      ["<5","<5"], ["~48,242","~48,242"], ["#3","#3"], ["XYZ 4","XYZ 4"],
      ["USD 25","25","USD"], ["-$1,234","-1,234","$"], ["(€123)","(123)","€"]
    ]) {
      fake.RichBridge.invoke = async () => ({series:"West",period:"Q2",line:"West: " + displayed + " (+12% vs Q3)",displayed,site:"sales.example.org"});
      const receipt = render("value-" + displayed);
      await receipt["Choose chart"].onclick();
      const text = receipt[""].textContent;
      assert(text.includes("Amount" + amount), text);
      assert(text.includes("The tooltip reads “West: " + displayed + " (+12% vs Q3)”. I read back the new draft."), text);
      if (currency) assert(text.includes("Currency" + currency), text);
      else assert.doesNotMatch(text, /Currency/);
    }
  });
  await run.check("only offer Learn spelling corrections when RichScribe draws it", async () => {
    for (const enabled of [false,true]) {
      const seen = [];
      fake.RichBridge = {async invoke(command, args) {
        assert.equal(command, "dictation_automatic_cleanup");
        assert.equal(args.on, null);
        return {enabled};
      }};
      fake.RichVisionGuide.offer({appendChild(n) {seen.push(n);}}, [
        {kind:"activity", showControl:{panel:"richscribe",id:"richscribe-learn-spelling"}}
      ]);
      assert.equal(seen[0].hidden, true);
      await Promise.resolve();
      assert.equal(seen[0].hidden, !enabled);
    }
  });
  await run.check("the fixed foot clips scrolling controls but never clips itself", async () => {
    const pinned = {};
    const foot = { contains: target => target === pinned, getClientRects: () => [1], getBoundingClientRect: () => ({top:460}) };
    const view = { querySelector: () => foot };
    assert.equal(fake.RichVisionGuide.visibleBottom(view, {}, 610), 460);
    assert.equal(fake.RichVisionGuide.visibleBottom(view, pinned, 610), 610);
  });
  await run.check("join both accessible labels and skip a disclosure's status", async () => {
    const button = {
      ownerDocument: { getElementById: id => ({ cloneNode: () => ({textContent: id, querySelectorAll: () => []}) }) },
      getAttribute: k => k === "aria-labelledby" ? "subject purpose" : "",
      querySelector: () => null, innerText: "Opus Fable"
    };
    assert.equal(fake.RichVisionGuide.controlName(button,"model"), "subject · purpose");
    button.querySelector = () => ({innerText:"Connected folders"});
    assert.equal(fake.RichVisionGuide.controlName(button,"folders"), "Connected folders");
    const catalog = require("../vision-controls.json");
    assert.equal(catalog["account-connection"], undefined);
    assert.equal(catalog["claude-quota"], undefined);
  });
  const bounds = box(0, 0, 250, 110);
  const control = box(88, 40, 36, 22);
  await run.check("the left tip leads unless only the right tip fits", async () => {
    const right = place(control, bounds, []);
    assert.equal(right.tip, "left");
    assert.equal(right.left, control.right + 8);
    assert.equal(right.top + right.height / 2, 51);
    const edge = box(206, 40, 36, 22);
    const left = place(edge, bounds, []);
    assert.equal(left.tip, "right");
    assert.equal(left.left + left.width, edge.left - 8);
    assert.ok(place(edge, bounds, [box(120, 43, 63, 12)]).leader);
    assert.equal(place(box(240, 40, 36, 22), bounds, []), null);
    // Too low a target to stand level with. The eye steps below, its corner still on the ring.
    const top = place(box(112, 1, 36, 10), bounds, []);
    assert.ok(top.top >= 0 && top.top + top.height / 2 > 11 && top.top + top.height / 2 < 40);
  });
  await run.check("a long row is pointed at from its own blank part and a crowded target from the nearest free spot", async () => {
    const row = box(20, 40, 200, 30), name = { ...box(24, 45, 60, 18) }, arrow = { ...box(208, 50, 8, 8), drawn: true };
    const eye = place(row, box(0, 0, 240, 110), [], 96, [name, arrow]);
    assert.equal(eye.tip, "left");
    assert.equal(eye.left, name.right + 8);
    assert.equal(eye.ring.right, name.right);
    const crowd = [box(0, 60, 250, 14), box(0, 5, 250, 14), box(0, 40, 70, 14), box(130, 40, 120, 14)];
    const spot = place(box(80, 40, 40, 14), box(0, 0, 250, 200), crowd);
    assert.ok(spot.leader);
    assert.ok(crowd.every(r => spot.left >= r.right || spot.left + spot.width <= r.left || spot.top >= r.bottom || spot.top + spot.height <= r.top));
  });
  await run.check("the underline sits between its own words and the next line", async () => {
    // Words from 20 to 40, the next line from 48, at any position across.
    const rows = (l, t, r, b) => t < 40 && b > 20 || b > 48 && t < 68;
    const line = fake.RichVisionGuide.underline({ left: 10, right: 90, top: 16, bottom: 47 }, rows, 200);
    assert.ok(line.top >= 40 && line.bottom <= 48, JSON.stringify(line));
    assert.equal(line.height, 3);
  });
  await run.check("a mark is shown large enough to read, with its whole phrase and room for the eye", async () => {
    const { cropFor } = fake.RichVisionGuide, size = { width: 2880, height: 2000 };
    for (const [box, width] of [[[.53, .033, .07, .019], 662], [[.18, .397, .435, .023], 746], [[.9, .97, .08, .019], 662]]) {
      const at = cropFor(box, size, width, 16, 28);
      assert.ok(at.zoom > width / size.width);
      const left = box[0] * size.width * at.zoom - at.left, right = left + box[2] * size.width * at.zoom;
      const top = box[1] * size.height * at.zoom - at.top;
      assert.ok(left >= 0 && right <= width && top >= 0 && top + box[3] * size.height * at.zoom <= at.height, JSON.stringify(at));
    }
    // A picture that is readable at its full width is shown whole across.
    assert.equal(cropFor([.4, .5, .2, .1], { width: 700, height: 300 }, 700, 16, 18).zoom, 1);
  });
  await run.check("only one visible switch with a known value qualifies", async () => {
    const button = {
      closest: () => null,
      getAttribute: key => key === "aria-checked" ? "false" : null,
      getClientRects: () => [control]
    };
    const panel = (...nodes) => ({ querySelectorAll: name => name === "Switch" ? nodes : [] });
    assert.equal(find(panel(button), "Switch").on, false);
    assert.equal(find(panel(button, button), "Switch"), null);
    assert.equal(find(panel(button), "Missing"), null);
    assert.equal(find(panel({ ...button, getClientRects: () => [] }), "Switch"), null);
    assert.equal(find(panel({ ...button, getAttribute: () => "Switch" }), "Switch"), null);
  });
  await run.check("do not point at stale, clipped or covered switches", async () => {
    const button = {
      isConnected: true, getBoundingClientRect: () => control,
      ownerDocument: { elementFromPoint: () => ({}) }, contains: () => false
    };
    assert.equal(position(button, bounds), null);
    const note = {closest: selector => selector === ".vision-layer"};
    const cover = {closest: () => null};
    button.ownerDocument.elementsFromPoint = () => [note, cover, button];
    assert.equal(position(button, bounds), null);
    assert.equal(position(button, box(0, 0, 120, 90)), null);
    assert.equal(position({ isConnected: false }, bounds), null);
  });
  await run.check("each guide selector belongs to the panel that draws it", async () => {
    const catalog = require("../vision-controls.json");
    const { offered } = fake.RichVisionGuide;
    const sound = { kind: "activity", showControl: { id: "startup-splash-sound-switch" } };
    const gallery = { kind: "activity", showControl: { id: "opening-animation-gallery" } };
    assert.equal(catalog[sound.showControl.id][1], "#splash-sound");
    assert.equal(catalog[gallery.showControl.id][1], "#openings-open");
    assert.equal(offered([]), null);
    assert.equal(offered([gallery, sound, { kind: "richMessage", showControl: {} }]), sound.showControl);
    assert.equal(offered([gallery, gallery]), gallery.showControl);
    const sources = {
      header: ["keep-alive.js"], settings: ["settings-button.js", "index.html", "chat-list.js", "spend.js", "codex-reviews.js", "meeting-notes.js"],
      richscribe: ["dictation.js"], richglance: ["glance-capture-settings.js"]
    };
    const panels = {};
    for (const [name, files] of Object.entries(sources)) {
      panels[name] = files.map(file => fs.readFileSync(require("node:path").join(__dirname, "..", file), "utf8")).join("\n");
    }
    for (const [id, [panel, selector]] of Object.entries(catalog)) {
      const key = selector.startsWith("[") ? selector.split("'")[1] : selector.slice(1);
      assert.ok(key && panels[panel].includes(key), id);
    }
    assert.equal(catalog["richscribe-automatic-cleanup"][1], "[data-act='automatic-cleanup']");
  });
  const browser = await loadPlaywright().webkit.launch();
  for (const [width, height, theme] of [[1024, 700, "dark"], [1400, 880, "light"], [1920, 1000, "light"]]) {
    await run.check(`one press shows each setting and covers nothing at ${width} by ${height}, ${theme}`, async () => {
      const page = await browser.newPage({ viewport: { width, height }, reducedMotion: "reduce" });
      await page.addInitScript(t => {
        localStorage.setItem("richos-theme", t);
        localStorage.setItem("richos-mock-config", JSON.stringify({ theme: t, font_scale: 100, user_name: null }));
        window.__RICHOS_MOCK_PRESET__ = { dictation: true, dictationView: { on: true, mic: "allowed", accessibility: "allowed" } };
      }, theme);
      await page.goto("file://" + require("node:path").join(UI_DIR, "index.html"));
      await page.waitForSelector("#set-btn");
      await leaveHome(page);
      const wrong = [];
      let seen = 0;
      for (const entry of Object.entries(require("../vision-controls.json"))) {
        if (entry[1][0] === "richglance") continue; // its sheet needs the Mac's own shell
        const at = await page.evaluate(shownBy, entry);
        if (!at) continue;
        seen++;
        if (at.gone || at.away || !at.joined || at.noteOnMark || at.eyeOn.length || at.noteOn.length) wrong.push(entry[0] + " " + JSON.stringify(at));
      }
      await page.close();
      assert.ok(seen > 30, "only " + seen + " settings were on this page");
      assert.deepEqual(wrong, []);
      return seen + " settings";
    });
  }
  for (const [width, height, theme] of [[1062, 870, "light"], [1400, 880, "dark"]]) {
    await run.check(`two things asked about are both marked and the answer stays in view at ${width} by ${height}, ${theme}`, async () => {
      const page = await browser.newPage({ viewport: { width, height }, reducedMotion: "reduce" });
      await page.addInitScript(t => {
        localStorage.setItem("richos-theme", t);
        localStorage.setItem("richos-mock-config", JSON.stringify({ theme: t, font_scale: 100, user_name: null }));
      }, theme);
      await page.goto("file://" + require("node:path").join(UI_DIR, "index.html"));
      await page.waitForSelector("#set-btn");
      await leaveHome(page);
      await page.waitForFunction(() => timelineModel.threadId);
      await page.evaluate(sendMarked);
      await page.waitForFunction(() => document.querySelectorAll(".vision-copy-frame .vision-tip svg").length > 0 &&
        document.querySelector(".vision-copy").textContent.includes("Late fee"));
      const seen = await page.evaluate(readMarks);
      assert.equal(seen.frames.length, 2, "both phrases are marked");
      for (const f of seen.frames) {
        assert.ok(f.text >= 14, "the marked words are " + f.text + " pixels high");
        assert.ok(f.lineUnder, "the line covers words: " + JSON.stringify(f));
      }
      assert.ok(seen.frames[0].eyeFree && seen.frames[0].eyeJoined, JSON.stringify(seen.frames[0]));
      assert.ok(seen.words >= 0, "the answer starts " + -seen.words + " pixels above the view");
      assert.match(seen.said, /Late fee/);
      assert.doesNotMatch(seen.said, /next step|other app/, "a document is no way through another app");
      // Another row in the same answer rebuilds its lane. The marks stay the same nodes, in place.
      assert.ok(await page.evaluate(async () => {
        const before = document.querySelector(".vision-copy"), at = before.getBoundingClientRect().top;
        const item = [...timelineModel.items.values()].find(i => i.id === "marked:answer");
        timelineModel.items.set(item.id, { ...item });
        scheduleRender();
        await new Promise(done => setTimeout(done, 100));
        const after = document.querySelector(".vision-copy");
        return before === after && Math.abs(after.getBoundingClientRect().top - at) < 1;
      }), "a repaint drew the marks again or moved them");
      // The whole picture is one press away.
      await page.click(".vision-copy-crop");
      const whole = await page.evaluate(() => {
        const img = document.querySelector("dialog.vision-preview[open] img").getBoundingClientRect();
        return img.width / img.height;
      });
      assert.ok(Math.abs(whole - 1440 / 1000) < .02);
      await page.click("dialog.vision-preview button");
      assert.equal(await page.evaluate(() => document.querySelector("dialog.vision-preview")), null);
      // The same picture as one step of several in another app.
      await page.reload();
      await page.waitForSelector("#set-btn");
      await leaveHome(page);
      await page.waitForFunction(() => timelineModel.threadId);
      await page.evaluate(sendMarked, { steps: true });
      await page.waitForSelector(".vision-copy");
      assert.match(await page.evaluate(() => document.querySelector(".vision-copy").textContent), /other app.*Capture the next step/s);
      // A passage as long as its line, on a page whose lines stand close.
      await page.reload();
      await page.waitForSelector("#set-btn");
      await leaveHome(page);
      await page.waitForFunction(() => timelineModel.threadId);
      await page.evaluate(sendMarked, { asked: ["Each bill is due within 30 days. A bill paid late carries interest at 1.5% a month on the sum, counted from the day after it was due and until it is paid."], pitch: 18 });
      await page.waitForFunction(() => document.querySelector(".vision-copy-frame .vision-tip svg"));
      const long = await page.evaluate(readMarks);
      assert.equal(long.frames.length, 2, "the long passage is in two parts");
      assert.equal(long.frames.filter(f => f.eyeFree !== null).length, 1, "one eye");
      for (const f of long.frames) assert.ok(f.text >= 13 && f.text < 24 && f.lineUnder, JSON.stringify(f));
      const lost = await page.evaluate(findLetters);
      assert.deepEqual(lost, [], "the letters are not found where they stand");
      await page.close();
    });
  }
  await browser.close();
  return run.report();
}
main().then(failed => { process.exitCode = failed ? 1 : 0; });
