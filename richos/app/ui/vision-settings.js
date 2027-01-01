"use strict";
// RICHVISION IN SETTINGS (round 173): whether Rich may use the Mac without asking and until when,
// one press that ends it and what shows while he has the pointer. The permission itself is only
// ever given on the Mac's own card (native/vision): nothing here can give it.
(function () {
  const bridge = window.RichBridge;
  const settings = window.RichSettings;
  if (!bridge || !settings) return;
  const FORMS = [["popup", "The popup"], ["bar", "The thin bar"], ["nothing", "Nothing"]];
  let now = null;
  let registered = false;
  let sheet = null;
  let runsOut = 0;

  const line = (s) => s.allowed === "always" ? "Always allowed" : s.allowed === "time" ? "Allowed until " + s.until : "Asks before each job";
  const sentence = (s) => s.allowed === "always" ? "Rich always uses your Mac without asking."
    : s.allowed === "time" ? "Rich uses your Mac without asking until " + s.until + "." : "Rich asks before each job.";
  const $ = (id) => document.getElementById(id);

  function paint() {
    const row = $("set-vision-state");
    if (row && now) row.textContent = line(now);
    if (!sheet || !now) return;
    $("vs-now").textContent = sentence(now);
    $("vs-end").hidden = now.allowed === "no";
    for (const [form] of FORMS) $("vs-" + form).setAttribute("aria-pressed", String(now.show === form));
  }

  async function read() {
    let state = null;
    try { state = await bridge.invoke("vision_allowed", {}); } catch (e) { /* no RichVision behind this page */ }
    if (!state) return;
    now = state;
    clearTimeout(runsOut);
    if (now.seconds > 0) runsOut = setTimeout(read, now.seconds * 1000 + 500);
    if (!registered) {
      registered = true;
      settings.registerVision({ open, paint, onOpen: read });
      document.getElementById("nr-vision").hidden = false;
    }
    paint();
    // RichVision's own page shows the same (`tool-pages.js`).
    window.dispatchEvent(new CustomEvent("richos:vision-allowed", { detail: now }));
  }

  function build() {
    if (sheet) return;
    sheet = document.createElement("div");
    sheet.id = "vision-settings";
    sheet.className = "overlay";
    sheet.hidden = true;
    sheet.setAttribute("role", "dialog");
    sheet.setAttribute("aria-labelledby", "vs-title");
    sheet.dataset.dismiss = "control:#vs-close";
    sheet.innerHTML = `
      <section class="overlay-panel dict-panel">
        <header class="dict-heading">
          <h2 id="vs-title" class="app-title app-title--sheet"><img class="app-title-icon" src="assets/app-icons/richvision-128.png" alt="" /><span class="app-title-name">RichVision</span></h2>
          <button id="vs-close" type="button" aria-label="Close RichVision settings"><svg viewBox="0 0 14 14" aria-hidden="true"><path d="M2 2l10 10M12 2 2 12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" /></svg></button>
        </header>
        <div class="vs-body">
          <section aria-labelledby="vs-using">
            <h3 id="vs-using">Using your Mac</h3>
            <p id="vs-now" role="status"></p>
            <button type="button" class="vs-btn" id="vs-end">Ask before each job</button>
            <p id="vs-error" role="alert" hidden></p>
          </section>
          <section aria-labelledby="vs-show">
            <h3 id="vs-show">While Rich has your pointer, show</h3>
            <div class="vs-forms" role="group" aria-labelledby="vs-show"></div>
            <p class="vs-soft">The eye on your pointer always shows that Rich has it.</p>
          </section>
        </div>
      </section>`;
    const forms = sheet.querySelector(".vs-forms");
    for (const [form, label] of FORMS) {
      const b = document.createElement("button");
      b.type = "button";
      b.id = "vs-" + form;
      b.textContent = label;
      b.addEventListener("click", async () => {
        try { await bridge.invoke("vision_show", { what: form }); } finally { read(); }
      });
      forms.appendChild(b);
    }
    document.body.appendChild(sheet);
    $("vs-close").addEventListener("click", close);
    sheet.addEventListener("click", (e) => { if (e.target === sheet) close(); });
    $("vs-end").addEventListener("click", async () => {
      say("");
      try { await bridge.invoke("vision_ask_each_job", {}); } catch (e) { say(String(e)); }
      await read();
      // The button goes with the permission. The keyboard stays in the sheet.
      if ($("vs-end").hidden) $("vs-close").focus();
    });
  }
  function say(text) {
    $("vs-error").textContent = text;
    $("vs-error").hidden = !text;
  }

  async function open() {
    settings.close();
    build();
    say("");
    sheet.hidden = false;
    paint();
    $("vs-close").focus();
    await read();
  }
  function close() {
    sheet.hidden = true;
    $("set-btn")?.focus();
  }

  window.RichVisionSettings = { FORMS, read };
  bridge.listen?.("rich://vision-allowed", read);
  read();
})();
