"use strict";
// DICTATION: THE SETTINGS ROW AND THE DICTATION SHEET. Round 19 (richos-hq
// design/mockups/rounds/round-19/dictation.html, states 5 to 12) and its more lines
// (dictation-more-lines.html: line 2, "Works only while RichOS is open", now for every copy, the
// CEO's 2026-10-08 decision that dictation runs only while RichOS runs; line 4, another app
// hiding keys; line 1, "On even when RichOS is closed", is no longer true anywhere and is not
// drawn), built to slice 2 of the dictation plan
// (richos-hq docs/plans/2026-10-08-dictation-anywhere.md revision 2, section 9; section 2 rows 5
// to 12; section 4). Measured against the CEO's words: "it all looks awesome. ... yes, also keep
// the sentence Iris wrote for when macOS shows when RichOS asks for the microphone." (2026-10-08)
// and "The user doesn't need to know that there is 'another hidden copy of RichOS in the
// background'. They only need to know what it looks like from their non-technical point of
// view." (2026-10-08): no line here names a copy of RichOS or anything running in the background.
//
// - THE ROW, behind DICTATION_READY: "Dictation" after Claude accounts, with its state line (Off,
//   On. Tap F1 to talk, Needs a permission, Waiting for macOS, Starting, Not working yet,
//   Paused: <app> is hiding your keys).
// - NEVER "ON" WITHOUT A WORKING TOOL (recheck finding 6): with no tool holding the key the
//   sheet says "Starting RichScribe…", and with a tool that watches no key "Not working yet: the
//   key is not being watched. Turn the switch off and on again." Both lines are new here.
// - THE SHEET: the switch, Your key (the strip, Press a different key), What macOS asks you for,
//   Accuracy, and on the right Try it here, the three bar states, the difference from talking to
//   Rich, and privacy.
// - TURNING IT ON asks macOS in the drawn order, the microphone and then Accessibility
//   (dictation_app.rs `Host`); while it waits for System Settings it reads the state once a
//   second, and when Accessibility is allowed RichOS comes back to the front on the sheet.
// - `window.RichDictation.turnOn`, which Rich's offer calls (main.js `answerDictationOffer`):
//   opens the sheet, runs the same flow, and answers `{on}` once it has settled.
// - THE OFF NOTICE: the chosen key pressed in RichOS's own window while dictation is off.
// - NO LINE UNDER THE MESSAGE BOX. Dictation is for other apps; inside RichOS, Talk to Rich is
//   the way to speak (the CEO, 2026-10-13, onboarding4.png: "Dictation is for other apps only,
//   not for RichOS"), so the composer's dictation line is gone.
//
// Every word is round 19's, quoted from the two mockup files. Every fact is the app's own
// (`dictation_status`); nothing here invents a state.
(function () {
  const bridge = window.RichBridge;
  if (!bridge) return;
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;" }[c]));
  const ICON = {
    mic: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0"/><path d="M12 18v3"/></svg>',
    cursor: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 4h2a2 2 0 0 1 1 .3A2 2 0 0 1 13 4h2"/><path d="M9 20h2a2 2 0 0 0 1-.3 2 2 0 0 0 1 .3h2"/><path d="M12 4.5v15"/><path d="M8 12h8"/></svg>',
    check: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>',
    info: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v5"/><path d="M12 7.6v.4"/></svg>',
    lock: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>',
    close: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>',
  };
  // Round 19's words, word for word (dictation.html and dictation-more-lines.html).
  const OFF_NOTICE = "RichScribe is off. Turn it on in Settings, under RichScribe.";
  const MODIFIER_REFUSED = "Command, Option, Control and Shift can't be used: anything you type while one is down would set off shortcuts. Use a function key, F1 to F19.";
  const TYPING_REFUSED = "That key types text. Use a function key, F1 to F19.";
  const MODIFIERS = ["Shift", "Control", "Alt", "Meta", "CapsLock", "Fn"];

  let view = null; // dictation_status
  let axWait = null; // { blurred } while the window waits for Accessibility in System Settings
  let micWait = null; // { blurred } while it waits for the microphone in System Settings
  let capture = null; // { err } while "Press a different key" waits
  let feedback = null; // "on": the drawn "RichScribe is on. Try it in the box on the right or in any app."
  let saved = false, savedTimer = null, lastRead = 0, reading = false, registered = false, nudged = false;
  let waiters = []; // RichDictation.turnOn's answers, given when the flow settles
  let flow = false;

  // ---- the facts, as the window draws them -----------------------------------------------
  const keyName = () => "F" + (view ? view.key : 1);
  // While the window waits for System Settings, a refused permission reads as being asked; while
  // turning it on, one not asked yet is the one macOS is about to ask for, so the card and the
  // rows never disagree for the moment between two prompts.
  function waiting(value, wait, next) {
    if (value === "allowed") return value;
    if (wait || (flow && next && view.on && value === "unknown")) return "asking";
    return value;
  }
  // Accessibility is next only once the microphone is allowed (round 19 state 7: the microphone
  // is being asked, Accessibility still says "Asked when you turn it on").
  const mic = () => !view ? "unknown" : waiting(view.mic, micWait, true);
  const ax = () => !view ? "unknown" : waiting(view.ax, axWait, view.mic === "allowed");
  // On, with another copy's tool holding the key: that tool types, so this copy's own
  // permissions decide nothing (plan section 7, "Two copies with dictation on": the other copy
  // says line 1). Seen in walk-7350bc140616: a second copy without its own grants said "Needs a
  // permission".
  const elsewhere = () => !!view && view.on && view.owner === "other";
  // On and both allowed (round 19 `ready()`), or on elsewhere.
  const ready = () => !!view && view.on && (elsewhere() || (mic() === "allowed" && ax() === "allowed"));
  // A tool holds the key and watches it: the sheet never says On without one (recheck finding 6).
  const toolWorking = () => !!view && view.owner !== "none" && !!view.keyTap;
  // Ready, a working tool, and nothing outside RichOS is stopping the key (more lines `works()`).
  const works = () => ready() && toolWorking() && !view.secure;
  const secureApp = () => view && view.secure && view.secure.app ? view.secure.app : null;
  const kcap = k => `<span class="dict-kcap">${esc(k)}</span>`;
  // Line 4, said the same way in the row's sheet and (slice 3) in the menu bar menu.
  function secureHead(k) {
    const a = secureApp();
    return a ? `<span class="dict-who">${esc(a)}</span> is hiding your keys from other apps, so ${kcap(k)} can't reach me.`
      : `Another app is hiding your keys, so ${kcap(k)} can't reach me.`;
  }
  function secureFix() {
    const a = secureApp();
    return a ? `Quitting ${esc(a)} fixes it.` : "Quitting the app where you last typed a password usually fixes it.";
  }

  async function call(cmd, args) {
    try { return await bridge.invoke(cmd, args || {}); }
    catch (e) { console.warn("[dictation] " + cmd + ": " + e); return null; }
  }
  async function read() {
    if (reading) return view;
    reading = true;
    try {
      const v = await call("dictation_status");
      if (v) {
        // The first read of a launch: dictation left on may never have been set up (he turned it
        // on, Accessibility was refused, and he quit, allowed it and reopened RichOS), so it is
        // set up once it works. The app opens the "RichScribe feature" conversation only when it
        // never did (`dictation_offer::feature_action`), so this never makes a second one
        // (second review rv-20261013T193550Z, finding 1).
        if (!view && v.on) setUpPending = true;
        view = v; lastRead = Date.now();
      }
    } finally { reading = false; }
    if (view && view.ready && !registered && window.RichSettings && window.RichSettings.registerDictation) {
      registered = true;
      window.RichSettings.registerDictation({ open, paint: paintRow });
    }
    // Accessibility allowed while nothing was waiting (allowed in System Settings with the sheet
    // closed): the tool makes its key tap now, once per connection.
    if (view && view.on && view.owner === "self" && view.ax === "allowed" && !view.keyTap) {
      if (!nudged) { nudged = true; call("dictation_permissions_changed", { forward: false }); }
    } else nudged = false;
    paint();
    // A turn-on that settled short of ready, finished later with the sheet closed (allowed in
    // System Settings, then back here): set up now (second review rv-20261013T183104Z, finding 1).
    if (sheet.hidden) announceSetUp();
    return view;
  }

  // ---- the Settings row ------------------------------------------------------------------
  // Round 19 `dictSub`, with the more lines.
  function rowLine() {
    if (!view.on) return ["Off", false];
    if (!elsewhere() && (mic() !== "allowed" || ax() !== "allowed")) return [mic() === "asking" || ax() === "asking" ? "Waiting for macOS" : "Needs a permission", true];
    if (view.secure) return [secureApp() ? `Paused: ${secureApp()} is hiding your keys` : "Paused: an app is hiding your keys", true];
    if (view.owner === "none") return ["Starting", false];
    if (!view.keyTap) return ["Not working yet", true];
    return [`On. Tap ${keyName()} to talk`, false];
  }
  function paintRow() {
    const line = document.getElementById("set-dictation-state");
    if (!line || !view) return;
    const [text, attention] = rowLine();
    line.textContent = text;
    line.hidden = false;
    line.classList.toggle("is-attention", attention);
  }

  // ---- the sheet -------------------------------------------------------------------------
  // BUILT THE FIRST TIME IT OPENS, NOT AT LOAD: a build where dictation is not there
  // (DICTATION_READY false) carries not one node of it, and the shell every other screen is
  // measured against (tests/contrast.js counts every text node, hidden or not) is unchanged.
  const sheet = document.createElement("div");
  sheet.id = "dictation-sheet"; sheet.className = "overlay"; sheet.hidden = true;
  sheet.setAttribute("role", "dialog");
  sheet.setAttribute("aria-labelledby", "dict-title"); sheet.setAttribute("data-dismiss", "control:#dict-close");
  const $ = id => document.getElementById(id);
  let col = null, tryBox = null, tryNote = null;
  function build() {
    if (sheet.isConnected) return;
    sheet.innerHTML = `<section class="overlay-panel dict-panel">
    <header class="dict-heading"><div><p class="dict-eyebrow">Settings</p><h2 id="dict-title" class="app-title app-title--sheet"><img class="app-title-icon" src="assets/app-icons/richscribe-128.png" alt="" /><span class="app-title-name">RichScribe</span></h2>
      <p class="dict-lede">Type with your voice in any app on your Mac. Your words appear where your cursor is.</p></div>
      <button id="dict-close" type="button" aria-label="Close RichScribe">${ICON.close}</button></header>
    <div class="dict-body"><div id="dict-col" class="dict-col"></div>
      <div class="dict-how">
        <h3 class="dict-how-title">Try it here</h3>
        <div id="dict-try" class="dict-try" contenteditable="true" spellcheck="false" role="textbox" aria-multiline="true" aria-label="Try RichScribe here" data-ph=""></div>
        <p id="dict-try-note" class="dict-how-p is-soft" hidden></p>
        <div class="dict-how-sec">
          <p class="dict-how-h">While you talk</p>
          <p class="dict-how-p is-soft">A small bar at the bottom of your screen shows I'm listening. It never takes your cursor away.</p>
          <div class="dict-samples" aria-hidden="true">
            <div class="dict-bar is-listen" id="dict-sample-listen"><span class="dict-orb">${ICON.mic}</span><span class="dict-meter"><i></i><i></i><i></i><i></i><i></i><i></i><i></i></span><span class="dict-label">Listening</span><span class="dict-time">0:03</span></div>
            <div class="dict-bar is-write"><span class="dict-orb"></span><span class="dict-label">Writing it down&hellip;</span></div>
            <div class="dict-bar is-done"><span class="dict-orb">${ICON.check}</span><span class="dict-label">Added</span></div>
          </div>
        </div>
        <div class="dict-how-sec">
          <p class="dict-how-h">Not the same as talking to me</p>
          <p class="dict-how-p is-soft">The round button beside my message box sends what you say to me. RichScribe only types. You read it, fix it if you like and send it yourself.</p>
        </div>
        <div class="dict-how-sec dict-priv">${ICON.lock}<p class="dict-how-p"><b>Your voice is transcribed on this Mac.</b> Requested writing assistance sends your text and transcribed editing instruction to Claude only after you allow it.</p></div>
      </div></div></section>`;
    document.body.appendChild(sheet);
    col = $("dict-col"); tryBox = $("dict-try"); tryNote = $("dict-try-note");
    $("dict-close").addEventListener("click", () => close());
  }

  let vocabulary = null, vocabularyBusy = false, vocabularyError = null, vocabularyForm = null;
  let vocabularyPicker = false, moreOptions = false, vocabularySaved = false, vocabularyEpoch = 0;
  let spellingMemory = null;
  function spellingOptions() {
    if (!automaticCleanup) return "";
    const pairs = spellingMemory?.pairs || [];
    const rows = pairs.map((pair, index) => {
      const conflict = pairs.some(other => (pair.signature && other.signature ? pair.heard === other.heard : other.from.toLowerCase() === pair.from.toLowerCase()) && other.to !== pair.to);
      const status = conflict ? "Paused because spellings conflict" : pair.confirmed ? "Learned" : "Waiting for a second correction";
      return `<div class="mo-row"><span class="mo-row-main"><span class="mo-row-t">${esc([pair.from, ...(pair.variants || [])].join(" / "))} → ${esc(pair.to)}</span><span class="mo-row-s">${status}${pair.signature ? " · Sign-offs only" : ""}</span></span><button type="button" class="voc-edit" data-act="forget-spelling" data-index="${index}" aria-label="Forget ${esc(pair.to)}" ${writingBusy ? "disabled" : ""}>Forget</button></div>`;
    }).join("");
    return `<div class="mo-row"><span class="mo-row-main"><span class="mo-row-t">Learn spelling corrections</span><span class="mo-row-s">When you dictate again in the same supported field, RichScribe can check a short stretch of text around the last insertion. It saves up to 64 name changes on this Mac across companies and records whether the text changed. After two matching corrections it can reuse a spelling. Turning this or automatic cleanup off erases saved changes.</span></span><button class="dict-switch" type="button" role="switch" data-act="learn-spelling" aria-label="Learn spelling corrections" aria-checked="${!!spellingMemory}" ${writingBusy ? "disabled" : ""}></button></div>${rows}<p class="mo-note">${ICON.info}<span>To recover the original wording after cleanup, press Option + ${esc(keyName())} before you dictate again. If the text has changed, you can copy the original instead.</span></p>`;
  }
  let writingAllowed = false, writingBusy = false, automaticCleanup = false, writingNotice = false, noticeFailed = false;
  // Turning writing assistance on from Settings shows the privacy notice Clean up and Rewrite
  // show: the same writing panel (writing-notice.js, writing-notice.css), over this sheet as the
  // menu shows it over the app. Continue is the consent; Not now, Escape or a click beside it
  // leave the switch off.
  function paintNotice() {
    const panel = sheet.querySelector(".dict-panel");
    let layer = $("dict-writing-notice");
    // The sheet under the notice takes no click, key or focus until the notice is answered.
    if (panel) for (const part of panel.children) if (part.matches(".dict-heading,.dict-body")) part.inert = writingNotice;
    if (!writingNotice || !panel) { if (layer) layer.remove(); return; }
    if (!layer) {
      const n = window.RichWritingNotice;
      const button = (action, label, quiet) => `<button type="button" class="dov-btn${quiet ? " is-quiet" : ""}" data-act="writing-${action}">${label}</button>`;
      layer = document.createElement("div");
      layer.className = "dict-wn"; layer.id = "dict-writing-notice";
      layer.innerHTML = `<div class="rpanel" id="dict-writing-panel" role="dialog" aria-labelledby="dict-writing-notice-t">${n.frame(n.title, "", n.body(button), n.actions(button), "dict-writing-notice-t")}</div>`;
      panel.appendChild(layer);
    }
    layer.querySelectorAll('[data-act="writing-cancel"], [data-act="writing-consent"]').forEach(b => { b.disabled = writingBusy; });
    // A consent that could not be saved is said in the notice, where the answer was given.
    let failed = layer.querySelector(".rp-status");
    if (noticeFailed && !failed) {
      failed = document.createElement("p"); failed.className = "rp-status is-bad"; failed.setAttribute("role", "alert");
      failed.textContent = "Your change wasn't saved. Try again.";
      layer.querySelector(".rp-body").appendChild(failed);
    } else if (!noticeFailed && failed) failed.remove();
  }
  function closeNotice() {
    writingNotice = false; noticeFailed = false; paintNotice();
    const sw = col && col.querySelector('[data-act="writing-allowed"]'); if (sw) sw.focus({preventScroll:true});
  }
  window.addEventListener("richos:company-order-changed", () => {
    if (!sheet.hidden && vocabularyPicker) paintSheet();
  });
  const chevron = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m8 5 7 7-7 7"/></svg>';
  const downChevron = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>';
  const arrow = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M4 12h16m-6-6 6 6-6 6"/></svg>';
  const plus = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>';

  async function readVocabulary(control) {
    if (sheet.hidden || vocabularyBusy || writingBusy) return;
    const epoch = ++vocabularyEpoch;
    let known = false;
    try {
      const replies = await Promise.allSettled([bridge.invoke("dictation_vocabulary", {}), bridge.invoke("dictation_writing_allowed", {on:null}), bridge.invoke("dictation_automatic_cleanup", {on:null})]);
      if (epoch !== vocabularyEpoch) return;
      if (replies[0].status !== "fulfilled") throw replies[0].reason;
      const next = replies[0].value;
      vocabulary = next;
      writingAllowed = replies[1].status === "fulfilled" && !!(replies[1].value && replies[1].value.allowed);
      spellingMemory = replies[2].status === "fulfilled" ? replies[2].value?.memory || null : null;
      automaticCleanup = replies[2].status === "fulfilled" && !!replies[2].value?.enabled;
      switch (control) {
        case "richscribe-learn-spelling":
        case "richscribe-automatic-cleanup": known = typeof replies[2].value?.enabled === "boolean"; break;
        case "richscribe-writing-assistance": known = typeof replies[1].value?.allowed === "boolean"; break;
        case "richscribe-live-preview": known = next.previewAvailable === true && typeof next.previewEnabled === "boolean"; break;
        default: known = true;
      }
      vocabularyError = null;
      if (vocabularyForm && vocabularyForm.company !== next.selectedCompany) {
        vocabularyForm.error = "The selected company changed. Choose the company again before saving this spelling.";
      }
    } catch (_error) {
      if (epoch === vocabularyEpoch) vocabularyError = "This vocabulary couldn't be read. Your words will be written without spelling changes.";
    }
    paint();
    return known && epoch === vocabularyEpoch;
  }

  function spellingPreview(form) {
    const spelling = form.spelling.trim(), trigger = (form.heardAs.trim() || spelling).toLowerCase();
    if (!spelling) return '<p class="voc-preview-t">Enter the correct spelling to see what changes.</p>';
    const sentence = trigger.charAt(0).toUpperCase() + trigger.slice(1);
    return `<p class="voc-preview-t">Replaces ‘${esc(trigger)}’ with ‘${esc(spelling)}’. Matches whole words, including at the start of a sentence.</p>
      <p class="voc-ex"><span class="voc-ex-from">“${esc(sentence)} is ready.”</span>${arrow}<span class="voc-ex-to">“<mark>${esc(spelling)}</mark> is ready.”</span></p>`;
  }

  function spellingFormHtml() {
    const form = vocabularyForm;
    return `<div class="voc-form" role="group" aria-labelledby="voc-form-t"><p class="voc-form-t" id="voc-form-t">${form.index === null ? "Add spelling" : "Edit spelling"}</p>
      <div class="voc-fields"><label class="voc-field"><span class="voc-label">Correct spelling</span><input class="voc-input" id="voc-spell" autocomplete="off" spellcheck="false" value="${esc(form.spelling)}" aria-describedby="voc-help" ${vocabularyBusy ? "disabled" : ""}></label>
      <label class="voc-field"><span class="voc-label">Heard as<span class="voc-optional">Optional</span></span><input class="voc-input" id="voc-heard" autocomplete="off" spellcheck="false" value="${esc(form.heardAs)}" placeholder="${esc(form.spelling.toLowerCase())}" aria-describedby="voc-help" ${vocabularyBusy ? "disabled" : ""}></label></div>
      <p class="voc-help" id="voc-help">This fixes the spelling when RichScribe hears these words. It does not teach pronunciation. You can add another mishearing later.</p>
      <div class="voc-preview" id="voc-preview">${spellingPreview(form)}</div>
      ${form.error ? `<p class="voc-err" id="voc-error" role="alert">${ICON.info}<span>${esc(form.error)}</span></p>` : ""}
      <div class="voc-form-acts"><button class="dict-btn" type="button" data-act="voc-cancel" ${vocabularyBusy ? "disabled" : ""}>Cancel</button><button class="dict-btn voc-save" id="voc-save" type="button" data-act="voc-save" ${vocabularyBusy || form.company !== vocabulary.selectedCompany ? "disabled" : ""}>${form.retry ? "Save again" : "Save"}</button></div></div>`;
  }

  function vocabularyHtml() {
    let html = `<section class="dict-sec" id="dict-vocabulary"><div class="dict-sec-h"><h4 class="dict-sec-t">Vocabulary</h4>${vocabularySaved ? '<span class="dict-saved" role="status">Saved.</span>' : ""}</div><p class="voc-lede">Personal spellings work anywhere you dictate. Use them for names or terms RichScribe consistently mishears.</p>`;
    if (!vocabulary) return html + `<p class="voc-state" role="status">${esc(vocabularyError || "Loading…")}</p></section>`;
    const companies = window.RichCompanyOrder(vocabulary.companies || []), selected = vocabulary.selectedCompany;
    const company = companies.find(c => c.id === selected);
    if (companies.length) {
      html += `<div class="voc-pick"><span class="voc-pick-l" id="voc-company-label">Spelling rules</span><div class="voc-pop"><button class="voc-select" type="button" id="voc-company" aria-labelledby="voc-company-label voc-company-name" aria-haspopup="listbox" aria-expanded="${vocabularyPicker}" aria-controls="voc-companies" data-act="voc-picker" ${vocabularyBusy || vocabularyForm ? "disabled" : ""}><span id="voc-company-name">${esc(company ? company.name : "Personal")}</span>${downChevron}</button>`;
      if (vocabularyPicker) {
        html += '<div class="voc-list" id="voc-companies" role="listbox" aria-labelledby="voc-company-label">';
        [{id:"",name:"Personal"}, ...companies].forEach(c => {
          const chosen = (selected || "") === c.id;
          html += `<button class="voc-opt" type="button" role="option" aria-selected="${chosen}" data-act="voc-company" data-company="${esc(c.id)}">${chosen ? ICON.check : '<span class="voc-nock"></span>'}${esc(c.name)}</button>`;
        });
        html += '</div>';
      }
      html += '</div></div>';
    }
    if (vocabularyError || vocabulary.error) html += `<div class="voc-warn" role="alert">${ICON.info}<p>${esc(vocabularyError || vocabulary.error)}</p></div>`;
    const rules = vocabulary.rules || [];
    if (rules.length) {
      const label = company ? `Spelling rules for ${company.name}` : "Personal spelling rules";
      html += `<div class="voc-table" role="table" aria-label="${esc(label)}"><div class="voc-tr voc-th" role="row"><span role="columnheader">Correct spelling</span><span role="columnheader">Heard as</span><span role="columnheader" aria-label="Actions"></span></div>`;
      rules.forEach((rule, index) => {
        if (vocabularyForm && vocabularyForm.index === index) {
          html += `<div role="row"><div role="cell" class="voc-edit-cell">${spellingFormHtml()}</div></div>`;
          return;
        }
        html += `<div class="voc-tr" role="row"><span class="voc-spell" role="cell">${esc(rule.spelling)}</span><span class="voc-heard" role="cell">${esc(rule.heardAs || rule.spelling.toLowerCase())}</span><span class="voc-acts" role="cell"><button class="dict-btn dict-btn-quiet" type="button" data-act="voc-edit" data-index="${index}" aria-label="Edit ${esc(rule.spelling)}" ${vocabularyBusy || vocabularyForm ? "disabled" : ""}>Edit</button><button class="dict-btn dict-btn-quiet" type="button" data-act="voc-remove" data-index="${index}" aria-label="Remove ${esc(rule.spelling)}" ${vocabularyBusy || vocabularyForm ? "disabled" : ""}>Remove</button></span></div>`;
      });
      html += '</div>';
    } else html += '<p class="voc-state">No spelling rules yet.</p>';
    if (vocabularyForm && vocabularyForm.index === null) html += spellingFormHtml();
    else if (!vocabularyForm) html += `<button class="dict-btn voc-add" type="button" data-act="voc-add" ${vocabularyBusy ? "disabled" : ""}>${plus}Add spelling</button>`;
    html += '</section>';
    const available = !!vocabulary.previewAvailable;
    html += `<section class="dict-sec"><button class="mo-toggle" type="button" data-act="voc-more" aria-expanded="${moreOptions}" aria-controls="dict-more-body">${chevron}More options<span class="mo-sum">Live preview ${!available ? "unavailable" : vocabulary.previewEnabled ? "on" : "off"}</span></button>`;
    if (moreOptions) html += `<div class="mo-body" id="dict-more-body"><div class="mo-row"><span class="mo-row-main"><span class="mo-row-t">Live preview</span><span class="mo-row-s">${available ? "See recent words while you speak. The final text may differ." : "Live preview isn't available on this Mac. RichScribe still works."}</span></span><button class="dict-switch" type="button" role="switch" data-act="voc-preview" aria-label="Live preview" aria-checked="${available && vocabulary.previewEnabled}" aria-disabled="${!available}" ${!available || vocabularyBusy ? "disabled" : ""}></button></div><div class="mo-row"><span class="mo-row-main"><span class="mo-row-t">Allow writing assistance with Claude</span><span class="mo-row-s">When you choose Clean up or Rewrite, your text and instruction are sent to Claude using your current account. Your voice stays on this Mac. This uses your Claude subscription limits. Permission is requested the first time you choose either action.</span></span><button class="dict-switch" type="button" role="switch" data-act="writing-allowed" aria-label="Allow writing assistance with Claude" aria-checked="${writingAllowed}" ${writingBusy ? "disabled" : ""}></button></div><div class="mo-row"><span class="mo-row-main"><span class="mo-row-t">Clean up automatically</span><span class="mo-row-s">RichScribe can send draft text while you speak and matching spelling hints to Claude Code using your current subscription. If Claude Code is unavailable and Codex reviews are enabled in RichOS, Codex can clean up the same text using your ChatGPT subscription. Longer recordings can use several requests. On Apple silicon, RichScribe downloads S1-mini by Superwhisper (484 MB) to format text on this Mac. RichScribe also checks spellings locally against your available RichFinder folders, Loro memory and saved vocabulary across companies. Your audio and file paths stay on this Mac.</span></span><button class="dict-switch" type="button" role="switch" data-act="automatic-cleanup" aria-label="Clean up automatically" aria-checked="${automaticCleanup}" ${writingBusy ? "disabled" : ""}></button></div>${spellingOptions()}<p class="mo-note">${ICON.info}<span>Your recent draft stays in memory for up to 30 minutes while RichOS is open. It isn't saved after you quit.</span></p></div>`;
    return html + '</section>';
  }

  async function saveVocabulary(company, rules) {
    if (vocabularyBusy) return;
    vocabularyBusy = true; vocabularyError = null; vocabularyEpoch++;
    if (vocabularyForm) vocabularyForm.error = null;
    paint();
    try {
      vocabulary = await bridge.invoke("dictation_set_vocabulary", { company: company || null, rules });
      vocabularyForm = null;
      vocabularyPicker = false;
      vocabularySaved = true;
      setTimeout(() => { vocabularySaved = false; paint(); }, 1600);
    } catch (error) {
      const message = typeof error === "string" ? error : error && error.message;
      if (vocabularyForm) {
        vocabularyForm.error = message || "Your change wasn't saved. The previous rules still apply.";
        vocabularyForm.retry = vocabularyForm.error === "Your change wasn't saved. The previous rules still apply.";
      }
      else vocabularyError = message || "Your change wasn't saved. The previous rules still apply.";
    } finally { vocabularyBusy = false; paint(); }
  }

  async function vocabularyAction(button) {
    if (vocabularyBusy && button.dataset.act !== "voc-more") return;
    switch (button.dataset.act) {
      case "voc-picker": vocabularyPicker = !vocabularyPicker; paint(); if (vocabularyPicker) col.querySelector('.voc-opt[aria-selected="true"]').focus(); break;
      case "voc-company": await saveVocabulary(button.dataset.company || null, null); $("voc-company").focus({preventScroll:true}); break;
      case "voc-add":
      case "voc-edit": {
        const index = button.dataset.act === "voc-edit" ? Number(button.dataset.index) : null;
        const rule = index === null ? {spelling:"",heardAs:""} : vocabulary.rules[index];
        vocabularyForm = {company:vocabulary.selectedCompany,index,spelling:rule.spelling,heardAs:rule.heardAs || "",error:null};
        vocabularyPicker = false; paint(); $("voc-spell").focus({preventScroll:true}); break;
      }
      case "voc-cancel": {
        vocabularyForm = null; paint();
        const next = $("voc-company") || col.querySelector('[data-act="voc-add"]');
        if (next) next.focus({preventScroll:true});
        break;
      }
      case "voc-save": {
        const form = vocabularyForm;
        if (!form || form.company !== vocabulary.selectedCompany) return;
        if (!form.spelling.trim()) { form.error = "Enter the correct spelling."; paint(); $("voc-spell").focus({preventScroll:true}); break; }
        const rules = (vocabulary.rules || []).slice(), rule = {spelling:form.spelling.trim(),heardAs:form.heardAs.trim()};
        if (form.index === null) rules.push(rule); else rules[form.index] = rule;
        await saveVocabulary(form.company, rules);
        if (!vocabularyForm) col.querySelector('[data-act="voc-add"]').focus({preventScroll:true});
        break;
      }
      case "voc-remove": await saveVocabulary(vocabulary.selectedCompany, vocabulary.rules.filter((_rule,index) => index !== Number(button.dataset.index))); break;
      case "voc-more": moreOptions = !moreOptions; paint(); break;
      case "writing-allowed":
      case "writing-consent": {
        if (writingBusy) return;
        if (!writingAllowed && button.dataset.act === "writing-allowed") {
          writingNotice = true; noticeFailed = false; paintNotice(); $("dict-writing-notice").querySelector('[data-act="writing-cancel"]').focus(); break;
        }
        const on = !writingAllowed;
        writingBusy = true; vocabularyEpoch++; paint(); paintNotice();
        try { const next = await bridge.invoke("dictation_writing_allowed", {on}); writingAllowed = !!next.allowed; vocabularyError = null; }
        catch (_error) { if (writingNotice) noticeFailed = true; else vocabularyError = "Your change wasn't saved. Try again."; }
        finally { writingBusy = false; paint(); }
        if (writingAllowed || !on) closeNotice(); else paintNotice();
        break;
      }
      case "writing-cancel": closeNotice(); break;
      case "writing-privacy": bridge.invoke("open_external", {target:window.RichWritingNotice.address}).catch(() => {}); break;
      case "learn-spelling":
      case "forget-spelling":
      case "automatic-cleanup": {
        if (writingBusy) return;
        writingBusy = true; vocabularyEpoch++; paint();
        try {
          const change = button.dataset.act === "forget-spelling" ? {forget:Number(button.dataset.index), generation:spellingMemory.generation}
            : button.dataset.act === "learn-spelling" ? {learn:!spellingMemory} : {on:!automaticCleanup};
          const next = await bridge.invoke("dictation_automatic_cleanup", change);
          spellingMemory = next.memory || null;
          automaticCleanup = !!next.enabled;
          vocabularyError = null;
        } catch (_error) {
          vocabularyError = "Your change wasn't saved. Try again.";
        } finally {
          writingBusy = false; paint();
        }
        break;
      }
      case "voc-preview": {
        vocabularyBusy = true; vocabularyEpoch++; paint();
        try { vocabulary = await bridge.invoke("dictation_set_preview", {on:!vocabulary.previewEnabled}); }
        catch (_error) { vocabularyError = "Your change wasn't saved. The previous rules still apply."; }
        finally { vocabularyBusy = false; paint(); }
        break;
      }
    }
  }

  sheet.addEventListener("input", event => {
    if (!vocabularyForm || !["voc-spell","voc-heard"].includes(event.target.id)) return;
    vocabularyForm.spelling = $("voc-spell").value;
    vocabularyForm.heardAs = $("voc-heard").value;
    vocabularyForm.error = null;
    vocabularyForm.retry = false;
    const error = $("voc-error"); if (error) error.remove();
    $("voc-preview").innerHTML = spellingPreview(vocabularyForm);
    const save = $("voc-save"); if (save) save.textContent = "Save";
    col.dataset.painted = sheetHtml();
  });
  sheet.addEventListener("keydown", event => {
    if (event.key === "Enter" && ["voc-spell", "voc-heard"].includes(event.target.id)) {
      event.preventDefault(); event.stopPropagation();
      const save = $("voc-save"); if (save && !save.disabled) vocabularyAction(save);
      return;
    }
    if (writingNotice && event.key === "Escape") {
      // Escape answers the notice alone, as Not now does; the sheet stays open.
      event.preventDefault(); event.stopPropagation();
      if (!writingBusy) closeNotice();
      return;
    }
    if (!vocabularyPicker) return;
    const options = Array.from(col.querySelectorAll(".voc-opt"));
    const at = options.indexOf(document.activeElement);
    if (event.key === "Escape") {
      event.preventDefault(); event.stopPropagation(); vocabularyPicker = false; paint(); $("voc-company").focus({preventScroll:true});
    } else if (["ArrowDown","ArrowUp","Home","End"].includes(event.key)) {
      event.preventDefault(); event.stopPropagation();
      const next = event.key === "Home" ? 0 : event.key === "End" ? options.length-1 : (at + (event.key === "ArrowUp" ? -1 : 1) + options.length) % options.length;
      options[next].focus();
    }
  });

  function permState(v, pane) {
    if (v === "allowed") return `<span class="dict-perm-ok">${ICON.check}Allowed</span>`;
    if (v === "asking") return `<span class="dict-perm-wait"><span class="dict-ring" aria-hidden="true"></span>macOS is asking you</span>`;
    if (v === "denied") return `<span class="dict-perm-no">Not allowed</span><button class="dict-btn" type="button" data-act="open-sys" data-pane="${pane}">Open System Settings</button>`;
    return `<span class="dict-perm-wait">Asked when you turn it on</span>`;
  }
  // The strip: esc, then seven keys from F1; a chosen key past F7 moves the window of keys.
  function keysHtml() {
    const n = view.key;
    let start = 1;
    if (n > 7) start = Math.min(n - 3, 13);
    const keys = [];
    if (start === 1) keys.push(`<span class="dict-key is-esc" aria-hidden="true">esc</span>`);
    for (let i = start; i < start + 7 && i <= 19; i++) keys.push(`<button class="dict-key" type="button" role="radio" aria-checked="${n === i}" data-act="key" data-k="${i}">F${i}</button>`);
    return `<div class="dict-keys" role="radiogroup" aria-label="RichScribe key">${keys.join("")}</div>`;
  }
  function sheetHtml() {
    const k = keyName();
    let st, cls = "";
    if (!view.on) st = "Off. Turn it on to type with your voice in Mail, Slack, your browser, anywhere.";
    else if (!elsewhere() && (mic() === "asking" || mic() === "unknown")) st = "Waiting for you to allow the microphone&hellip;";
    else if (!elsewhere() && mic() === "denied") { st = "Not working yet: macOS has not allowed the microphone."; cls = " is-attention"; }
    else if (!elsewhere() && (ax() === "asking" || ax() === "unknown")) st = "Waiting for you to allow Accessibility&hellip;";
    else if (!elsewhere() && ax() === "denied") { st = "Not working yet: macOS has not let me type into other apps."; cls = " is-attention"; }
    // line 4: another app left Secure Event Input on
    else if (view.secure) { st = `Paused: ${secureHead(k)} <span class="dict-fix">${secureFix()}</span>`; cls = " is-attention"; }
    // no tool holds the key yet (it is starting, or it could not start): never "On"
    else if (view.owner === "none") { st = "Starting RichScribe&hellip;"; }
    // the tool runs but watches no key: never "On" (recheck finding 6)
    else if (!view.keyTap) { st = "Not working yet: the key is not being watched. Turn the switch off and on again."; cls = " is-attention"; }
    // On, whichever copy's tool holds the key: round 19's line, true for both
    else { st = `On. Tap ${kcap(k)} in any app, talk and tap it again.`; cls = " is-on"; }
    const warn = view.on && ((!elsewhere() && (mic() === "denied" || ax() === "denied")) || (ready() && !!view.secure) || (ready() && view.owner !== "none" && !view.keyTap));
    // The gold card only with a tool that holds the key and watches it (recheck finding 6).
    let html = `<div class="dict-card${view.on && !warn && toolWorking() ? " is-on" : ""}${warn ? " is-warn" : ""}"><span class="dict-spine"></span>
      <div class="dict-card-main"><h3 class="dict-card-title">Dictate in any app</h3><p class="dict-card-sub${cls}" id="dict-state">${st}</p></div>
      <button class="dict-switch" id="dict-switch" type="button" role="switch" data-act="toggle-on" aria-checked="${view.on}" aria-label="Dictate in any app"></button></div>`;
    // line 2: dictation works only while RichOS is open (every copy; the CEO, 2026-10-08), on or off
    html += `<p class="dict-copy-note" id="dict-copy-note">${ICON.info}<span><b>Works only while RichOS is open.</b> When you quit RichOS, RichScribe stops until you open it again.</span></p>`;
    if (feedback === "on" && works()) html += `<p class="dict-feedback" id="dict-feedback" role="status">${ICON.check}<span>RichScribe is on. Try it in the box on the right or in any app.</span></p>`;
    // the key
    html += `<section class="dict-sec"><div class="dict-sec-h"><h4 class="dict-sec-t">Your key</h4><span class="dict-sec-note">Tap once to start, once more to stop. Nothing to hold down.</span></div>`;
    if (capture) {
      html += `<div class="dict-key-wait"><span class="dict-key" aria-hidden="true">?</span><p class="dict-key-say"><b>Press the key you want to use.</b> Esc to cancel.</p><button class="dict-btn" id="dict-capture-cancel" type="button" data-act="capture-cancel">Cancel</button></div>`;
      html += capture.err ? `<p class="dict-key-err" id="dict-key-err" role="alert">${esc(capture.err)}</p>` : `<p class="dict-key-say is-soft">Any function key works, F1 to F19.</p>`;
    } else {
      html += keysHtml();
      html += `<div class="dict-key-row"><p class="dict-key-say">${k === "F1" ? "<b>F1</b> is the key just right of <b>esc</b>." : `<b>${esc(k)}</b> starts and stops RichScribe.`} Pick one you rarely use.</p><button class="dict-btn dict-btn-quiet" id="dict-capture" type="button" data-act="capture">Press a different key</button></div>`;
    }
    html += `</section>`;
    // permissions
    html += `<section class="dict-sec"><div class="dict-sec-h"><h4 class="dict-sec-t">What macOS asks you for</h4><span class="dict-sec-note">Once, when you turn it on.</span></div>
      <div class="dict-perm" data-perm="microphone"><span class="dict-perm-ic">${ICON.mic}</span><span><span class="dict-perm-t">Microphone</span><span class="dict-perm-s">So I can hear you, only while you dictate.</span></span><span class="dict-perm-state">${permState(mic(), "microphone")}</span></div>
      <div class="dict-perm" data-perm="accessibility"><span class="dict-perm-ic">${ICON.cursor}</span><span><span class="dict-perm-t">Accessibility</span><span class="dict-perm-s">So I can type your words where your cursor is, in any app.</span></span><span class="dict-perm-state">${permState(ax(), "accessibility")}</span></div></section>`;
    // accuracy
    html += `<section class="dict-sec"><div class="dict-sec-h"><h4 class="dict-sec-t" id="dict-acc-h">Accuracy</h4>${saved ? `<span class="dict-saved" role="status">Saved.</span>` : ""}</div>
      <div class="dict-choice" role="radiogroup" aria-labelledby="dict-acc-h">
        <button class="dict-opt" type="button" role="radio" data-act="accuracy" data-v="accurate" aria-checked="${view.accuracy !== "fast"}"><span class="dict-radio"></span><span><span class="dict-opt-t">More accurate</span><span class="dict-opt-s">Gets names and jargon right more often. With automatic cleanup on Apple silicon, RichScribe downloads a 630 MB model to transcribe while you speak.</span></span></button>
        <button class="dict-opt" type="button" role="radio" data-act="accuracy" data-v="fast" aria-checked="${view.accuracy === "fast"}"><span class="dict-radio"></span><span><span class="dict-opt-t">Faster</span><span class="dict-opt-s">Your words appear in about half a second. Names are misheard a little more often.</span></span></button>
      </div></section>`;
    html += vocabularyHtml();
    return html;
  }
  function paintSheet() {
    if (sheet.hidden || !view || !col) return;
    const html = sheetHtml();
    if (html !== col.dataset.painted) {
      if (window.RichRedraw.defer(col, paintSheet)) return;
      const active = document.activeElement && col.contains(document.activeElement) ? document.activeElement : null;
      const selection = active && typeof active.selectionStart === "number" ? [active.selectionStart, active.selectionEnd, active.selectionDirection] : null;
      const back = active ? (active.id || (active.dataset.act + ":" + (active.dataset.k || active.dataset.v || active.dataset.pane || ""))) : null;
      col.innerHTML = html;
      col.dataset.painted = html;
      if (back) {
        const [act, val] = back.split(":");
        const again = $(back) || col.querySelector(`[data-act="${act}"]${val ? `[data-k="${val}"],[data-act="${act}"][data-v="${val}"],[data-act="${act}"][data-pane="${val}"]` : ""}`);
        if (again) {
          again.focus({preventScroll:true});
          if (selection && again.setSelectionRange) again.setSelectionRange(...selection);
        }
      }
    }
    tryBox.dataset.ph = works() ? `Click here, tap ${keyName()} and say something.`
      : ready() && view.secure ? "You can try it here once your keys are back."
      : ready() && !toolWorking() ? "You can try it here once RichScribe has started."
      : view.on ? "Allow both permissions on the left to try it here." : "Turn RichScribe on to try it here.";
    tryNote.textContent = works() ? "This box is only for trying. Your words go wherever your cursor is." : "";
    tryNote.hidden = !works();
  }
  function paint() {
    paintRow();
    paintSheet();
    paintRail();
    // Round 70's tools card and the line above the message box paint from the same facts.
    window.dispatchEvent(new CustomEvent("richos:dictation-state"));
  }
  /// The navigation rail's RichScribe item (round 58): shown where RichScribe is in this build,
  /// with its gold dot while RichScribe is on and waits on a Mac permission.
  function paintRail() {
    if (!window.RichNavRail || !view) return;
    window.RichNavRail.setScribe({
      available: !!view.ready,
      needsPermission: !!view.on && !elsewhere() && (mic() !== "allowed" || ax() !== "allowed"),
    });
  }

  // ---- the sample bar breathes, while the sheet shows and motion is welcome ---------------
  // Only while the sheet shows: `open()` starts it, and it stops itself once the sheet is shut.
  const still = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  let breathing = false;
  function breathe(now) {
    if (sheet.hidden || still) { breathing = false; return; }
    {
      const W = [.5, .75, .92, 1, .92, .75, .5];
      const level = .55 + .35 * Math.abs(Math.sin(now / 420)) * (.7 + .3 * Math.sin(now / 1300));
      const bars = sheet.querySelectorAll("#dict-sample-listen .dict-meter i");
      bars.forEach((b, i) => { b.style.transform = `scaleY(${Math.max(.12, level * W[i] * (.85 + .15 * Math.sin(now / 80 + i)))})`; });
      const sample = $("dict-sample-listen");
      if (sample) sample.style.setProperty("--lvl", level.toFixed(3));
    }
    requestAnimationFrame(breathe);
  }

  // ---- turning it on: the microphone, then Accessibility, in the drawn order --------------
  function settle() {
    flow = false;
    const answer = { on: ready() };
    const pending = waiters; waiters = [];
    pending.forEach(resolve => resolve(answer));
  }
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  function placeCaret() {
    if (sheet.hidden || !tryBox) return;
    tryBox.focus({ preventScroll: true });
    const range = document.createRange(); range.selectNodeContents(tryBox); range.collapse(false);
    const sel = getSelection(); sel.removeAllRanges(); sel.addRange(range);
  }
  // The line under the card ("RichScribe is on. Try it in the box on the right or in any app.")
  // is DECIDED here, where the flow reaches On, on round 19's own condition (dictation.html
  // `turnOn`, `afterGrant`, `ss-tog`: `if (ready()) S.feedback = "on"`), and DRAWN by `sheetHtml`
  // only once the tool holds the key and watches it (`works()`; never On without a working tool).
  // D18 (Ray's candidate 46 walk, runs A2 and T3): deciding it on `works()` here left it unset
  // for good, because the tool reports its key tap after the window has told it the permission
  // changed (0.09 s after the switch in System Settings, walk-2882d6930ecc), and nothing decided
  // it again once the tap came.
  function becameReady() {
    if (ready()) feedback = "on";
    paint();
    settle();
    placeCaret();
    if (sheet.hidden) announceSetUp();
  }
  // **SET UP, SAID ONCE** (the CEO, 2026-10-13, onboarding5.png): a turn-on that worked is
  // announced as `richos:dictation-set-up` when the sheet closes, so the key named in the
  // "RichScribe feature" conversation is the one he picked in the sheet (main.js listens). If it
  // became ready with the sheet already closed (Accessibility allowed later), it is said then.
  let setUpPending = false;
  function announceSetUp() {
    if (!setUpPending || !ready()) return;
    setUpPending = false;
    window.dispatchEvent(new CustomEvent("richos:dictation-set-up"));
  }
  async function turnOn() {
    if (flow) return;
    flow = true; feedback = null; setUpPending = true;
    const v = await call("dictation_set_on", { on: true });
    if (v) view = v;
    await proceed();
  }
  async function proceed() {
    flow = true;
    paint();
    if (!view || !view.on) return settle();
    // Another copy has the key: nothing here to ask macOS for.
    if (elsewhere()) return becameReady();
    if (view.mic === "unknown") {
      const v = await call("dictation_ask_microphone");
      if (v) view = v;
      paint();
      // macOS answers on its own; read it once a second until it has.
      for (let i = 0; view && view.on && view.mic === "asking" && i < 600; i++) { await sleep(1000); await read(); }
    }
    if (!view || !view.on || view.mic !== "allowed") { paint(); return settle(); }
    if (view.ax !== "allowed") {
      const prompted = await call("dictation_ask_accessibility");
      if (prompted === true) { axWait = { blurred: false }; paint(); watch(); return; }
      await read();
      if (view && view.ax === "allowed") return becameReady();
      return settle();
    }
    becameReady();
  }
  async function turnOff() {
    axWait = null; micWait = null; feedback = null; setUpPending = false;
    const v = await call("dictation_set_on", { on: false });
    if (v) view = v;
    paint();
    settle();
  }

  // While the window waits for System Settings it reads the state once a second. Accessibility
  // allowed: the tool makes its key tap, RichOS comes to the front on the sheet. The microphone
  // allowed there: the flow goes on to Accessibility.
  let watching = null;
  function watch() {
    if (watching) return;
    watching = setInterval(async () => {
      if (!axWait && !micWait) { clearInterval(watching); watching = null; return; }
      await read();
      if (!view) return;
      if (axWait && view.ax === "allowed") {
        axWait = null;
        await call("dictation_permissions_changed", { forward: true });
        await read();
        becameReady();
      } else if (micWait && view.mic === "allowed") {
        micWait = null;
        await call("dictation_permissions_changed", { forward: true });
        if (view.on) proceed();
        else paint();
      }
    }, 1000);
  }
  // macOS's Accessibility prompt and System Settings take the front from RichOS. When RichOS has
  // the front again and is still not allowed, he said no (or closed System Settings): the drawn
  // denied line, with Open System Settings.
  addEventListener("blur", () => { if (axWait) axWait.blurred = true; if (micWait) micWait.blurred = true; });
  addEventListener("focus", () => {
    // Back from System Settings with a turn-on still pending and the sheet closed: read once, so
    // a permission allowed there finishes setting dictation up.
    if (setUpPending && sheet.hidden && !axWait && !micWait) { read(); return; }
    if (!(axWait && axWait.blurred) && !(micWait && micWait.blurred)) return;
    setTimeout(async () => {
      await read();
      if (axWait && axWait.blurred && view && view.ax !== "allowed") { axWait = null; paint(); settle(); }
      if (micWait && micWait.blurred && view && view.mic !== "allowed") { micWait = null; paint(); settle(); }
    }, 1500);
  });

  // ---- choosing the key -------------------------------------------------------------------
  async function pickKey(n, fromCard) {
    const wasCapturing = !!capture;
    capture = null;
    if (wasCapturing) call("dictation_capture_key", { on: false });
    const v = await call("dictation_set_key", { key: n });
    if (v) view = v;
    paint();
    // The "RichScribe feature" message names the key; a new key replaces it (main.js listens).
    if (v) window.dispatchEvent(new CustomEvent("richos:dictation-key-changed"));
    // The tools card shows the key it picked in place, so neither the sheet's focus nor its toast.
    if (fromCard) return;
    const strip = (col && col.querySelector(`[data-act="key"][data-k="${n}"]`)) || $("dict-capture");
    if (strip) strip.focus();
    if (window.RichSettings && window.RichSettings.toast) window.RichSettings.toast(`RichScribe now starts and stops with F${n}.`);
  }
  async function startCapture() {
    capture = { err: null };
    paint();
    const cancel = $("dict-capture-cancel");
    if (cancel) cancel.focus();
    // Through the tool's key tap when there is one, so an Apple top-row key is captured as the
    // key it is; the window's own keys answer too.
    await call("dictation_capture_key", { on: true });
  }
  function stopCapture() {
    if (!capture) return;
    capture = null;
    call("dictation_capture_key", { on: false });
    paint();
    const again = $("dict-capture");
    if (again) again.focus();
  }
  if (bridge.listen) {
    // The tool's menu bar menu (slice 3) writes `on` and the accuracy itself, and its Fix it and
    // Dictation settings… ask for this sheet: read again, or open it.
    bridge.listen("dictation-settings-changed", () => { read(); readVocabulary(); });
    // A sheet request is kept by the app until a page takes it (third review, finding 4): this
    // page takes it on the event, and as it boots, so a request made while no page existed
    // (RichOS kept running by its work with the window closed) still opens the sheet.
    bridge.listen("dictation-open-sheet", () => { call("dictation_take_sheet_request"); open(); });
    call("dictation_take_sheet_request").then(pending => { if (pending === true) open(); });
    bridge.listen("rich://dictation", event => {
      const p = event && event.payload !== undefined ? event.payload : event;
      if (p && p.key && capture) { pickKey(Number(p.key)); return; }
      read();
    });
  }

  // ---- the sheet's controls ---------------------------------------------------------------
  sheet.addEventListener("click", async event => {
    // A click beside the writing notice, on the sheet or around it, answers the notice alone.
    if (writingNotice && (event.target === sheet || event.target.id === "dict-writing-notice")) { if (!writingBusy) closeNotice(); return; }
    if (event.target === sheet) { close(); return; }
    const b = event.target.closest("[data-act]");
    if (!b || !sheet.contains(b)) return;
    if (b.dataset.act.startsWith("voc-") || ["writing-allowed", "writing-consent", "writing-cancel", "writing-privacy", "automatic-cleanup", "learn-spelling", "forget-spelling"].includes(b.dataset.act)) { await vocabularyAction(b); return; }
    switch (b.dataset.act) {
      case "toggle-on": {
        // Said at once, so a second press reads the switch it sees rather than the one in flight.
        const on = !(view && view.on);
        if (view) view.on = on;
        if (on) turnOn(); else turnOff();
        break;
      }
      case "open-sys": {
        if (b.dataset.pane === "accessibility") axWait = { blurred: false };
        else if (b.dataset.pane === "microphone") micWait = { blurred: false };
        paint(); watch();
        await call("dictation_open_settings", { pane: b.dataset.pane });
        break;
      }
      case "key": pickKey(Number(b.dataset.k)); break;
      case "capture": startCapture(); break;
      case "capture-cancel": stopCapture(); break;
      case "accuracy": {
        const v = await call("dictation_set_accuracy", { accuracy: b.dataset.v });
        if (v) view = v;
        saved = true; paint();
        clearTimeout(savedTimer);
        savedTimer = setTimeout(() => { saved = false; paint(); }, 1600);
        break;
      }
    }
  });
  sheet.addEventListener("keydown", event => {
    if (event.key !== "Tab") return;
    // While the writing notice is up, Tab stays in it: the sheet under it waits for its answer.
    const root = (writingNotice && $("dict-writing-panel")) || sheet;
    const controls = [...root.querySelectorAll("button, input, textarea, select, [contenteditable], [tabindex='0']")].filter(n => !n.disabled && n.getClientRects().length);
    if (!controls.length) return;
    if (root !== sheet) {
      event.preventDefault();
      const at = controls.indexOf(document.activeElement);
      controls[at < 0 ? 0 : (at + (event.shiftKey ? -1 : 1) + controls.length) % controls.length].focus();
      return;
    }
    if (event.shiftKey && document.activeElement === controls[0]) { event.preventDefault(); controls[controls.length - 1].focus(); }
    else if (!event.shiftKey && document.activeElement === controls[controls.length - 1]) { event.preventDefault(); controls[0].focus(); }
  });
  // The keyboard, before anything else hears it: key capture first, then the off notice.
  const isDictKey = e => !!view && (e.key === keyName() || (view.key === 1 && (e.key === "F13" || e.code === "F13")));
  document.addEventListener("keydown", e => {
    if (capture && !sheet.hidden) {
      e.preventDefault(); e.stopPropagation();
      if (e.key === "Escape") { stopCapture(); return; }
      const f = /^F([1-9]|1[0-9])$/.exec(e.key);
      if (f) { pickKey(Number(f[1])); return; }
      if (e.repeat) return;
      capture.err = MODIFIERS.includes(e.key) ? MODIFIER_REFUSED : TYPING_REFUSED;
      paint();
      return;
    }
    if (view && view.ready && !view.on && isDictKey(e) && !e.repeat) {
      e.preventDefault();
      if (window.RichSettings && window.RichSettings.toast) window.RichSettings.toast(OFF_NOTICE);
    }
  }, true);

  let opening = 0;
  function showSheet() {
    opening++;
    if (window.RichSettings && window.RichSettings.close) window.RichSettings.close();
    build();
    sheet.hidden = false;
    col.dataset.painted = "";
    paint();
    if (!breathing) { breathing = true; requestAnimationFrame(breathe); }
    $("dict-close").focus();
  }
  function open() {
    showSheet();
    const id = opening;
    readVocabulary();
    read().then(() => {
      // On but never asked (a flow that ended with RichOS): it is on, so asking goes on.
      if (id === opening && !sheet.hidden && view && view.on && !flow && (view.mic === "unknown" || (view.mic === "allowed" && view.ax === "unknown"))) proceed();
    });
  }
  // Guidance never resumes permission setup. Read this opening's switches
  // once, then let the caller point at a visible, uniquely identified switch.
  async function showControl(control) {
    if (!sheet.hidden || flow || writingBusy || vocabularyBusy || !view?.ready) return null;
    moreOptions = ["richscribe-live-preview", "richscribe-writing-assistance",
      "richscribe-automatic-cleanup", "richscribe-learn-spelling"].includes(control);
    showSheet();
    const id = opening;
    const known = await readVocabulary(control);
    if (id !== opening || sheet.hidden) return;
    return known ? sheet : null;
  }
  function close() {
    opening++;
    if (capture) stopCapture();
    sheet.hidden = true;
    vocabularyEpoch++; vocabularyPicker = false; writingNotice = false; paintNotice();
    feedback = null;
    if (!axWait && !micWait) { settle(); announceSetUp(); }
    queueMicrotask(() => { const btn = document.getElementById("set-btn"); if (btn) btn.focus(); });
  }

  // ---- round 70's tools card: turning RichScribe on in the conversation ----------------------
  // The card asks the same three things as this sheet, with its words: the key, then each of the
  // two things macOS asks, each when he presses its Allow (richos-hq design/mockups/rounds/round-70,
  // step 7). It drives the same switch, prompts and watch as the sheet, so the two never disagree,
  // and a turn-on that ends ready is announced as set up exactly as the sheet's is.
  // The permissions the card's presses are asking macOS for, while they ask. One per permission,
  // so a press of one never waits on, or is swallowed by, the other's.
  const cardAsking = new Set();
  function cardPerm(pane) {
    if (!view) return "unknown";
    const value = pane === "microphone" ? view.mic : view.ax;
    if (value === "allowed") return "allowed";
    if (cardAsking.has(pane) || value === "asking" || (pane === "microphone" ? micWait : axWait)) return "asking";
    return value;
  }
  /// The switch on, once: the card's first Allow is the turn-on.
  async function cardSwitchOn() {
    if (!view) await read();
    if (!view || !view.ready) return false;
    if (!view.on) {
      setUpPending = true;
      const v = await call("dictation_set_on", { on: true });
      if (v) view = v;
      paint();
    }
    return !!(view && view.on);
  }
  async function cardAllow(pane) {
    if (cardAsking.has(pane)) return;
    cardAsking.add(pane);
    try {
      if (!(await cardSwitchOn())) return;
      paint();
      if (pane === "microphone" && view.mic !== "allowed") {
        const v = await call("dictation_ask_microphone");
        if (v) view = v;
        paint();
        // macOS answers on its own; read it once a second until it has.
        for (let i = 0; view && view.on && view.mic === "asking" && i < 600; i++) { await sleep(1000); await read(); }
      } else if (pane === "accessibility" && view.ax !== "allowed") {
        const prompted = await call("dictation_ask_accessibility");
        if (prompted === true) {
          // The watch reads once a second and finishes setting it up when it is allowed.
          axWait = { blurred: false };
          return;
        }
        await read();
      }
    } finally {
      cardAsking.delete(pane);
      if (axWait) { paint(); watch(); }
    }
    if (axWait) return;
    if (view && view.mic === "allowed" && view.ax === "allowed") {
      // `read` nudges the tool to make its key tap once Accessibility is allowed.
      await read();
      becameReady();
      return;
    }
    paint();
  }
  /// Turn on with nothing left to ask (both permissions granted already, say after RichScribe was
  /// switched off in Settings): the switch goes on, and it is set up as the sheet's turn-on is.
  async function cardStart() {
    if (!(await cardSwitchOn())) return;
    await read();
    if (view && view.mic === "allowed" && view.ax === "allowed") becameReady();
    else paint();
  }
  async function cardOpenSettings(pane) {
    if (pane === "accessibility") axWait = { blurred: false };
    else micWait = { blurred: false };
    setUpPending = true;
    paint();
    watch();
    await call("dictation_open_settings", { pane });
  }

  window.RichDictation = {
    /** Round 70's tools card (suite-tools.js). `status()` is null until the first read. */
    card: {
      status: () => view && view.ready ? {
        on: !!view.on, key: view.key, mic: cardPerm("microphone"), ax: cardPerm("accessibility"), works: works(),
      } : null,
      setKey: (n) => pickKey(n, true),
      allow: cardAllow,
      start: cardStart,
      openSettings: cardOpenSettings,
      /** Starts a dictation where the cursor is, as a tap of the key would. `true` when the tool was told. */
      listen: async () => (await call("dictation_listen")) === true,
    },
    open, showControl, closeGuide: close,
    /** Rich's offer (main.js): open the sheet and turn dictation on, in the drawn order.
     *  Answers `{on}` once the flow has settled: `true` when dictation is on and both
     *  permissions are allowed. */
    turnOn() {
      open();
      return new Promise(resolve => { waiters.push(resolve); turnOn(); });
    },
  };

  // The row and the off notice need the state once at start; while the row
  // or the sheet shows, it is read again every 2 s (another app's hidden keys come and go).
  read();
  setInterval(() => {
    if (document.hidden || !view || !view.ready) return;
    const row = document.getElementById("set-dictation-open");
    const visible = !sheet.hidden || (row && row.getClientRects().length);
    if (visible && Date.now() - lastRead >= 2000) read();
  }, 1000);
})();
