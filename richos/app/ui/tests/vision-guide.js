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

async function main() {
  const { createRun } = require("./lib/harness");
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
    assert.ok(place(box(112, 1, 36, 10), bounds, []).leader);
  });
  await run.check("the eye stays outside the sent picture at the marked line", async () => {
    const frame = box(200, 35, 480, 200);
    for (const scale of [1, 1.5, 2]) {
      for (const tip of ["left", "right"]) {
        const p = fake.RichVisionGuide.copyPosition(box(350, 100, 64, 20), frame, scale, tip);
        assert.equal(p.width, 56 * scale);
        assert.equal(p.top + p.height / 2, 110);
        assert.ok(tip === "left" ? p.left > frame.right : p.left + p.width < frame.left);
      }
    }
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
  return run.report();
}
main().then(failed => { process.exitCode = failed ? 1 : 0; });
