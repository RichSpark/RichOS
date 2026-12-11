"use strict";
// CALL FILING in the main window: which company each call belongs to (richos-hq
// docs/prds/2026-12-10-call-to-company.md; the CEO's chosen design, design round 146, ported as
// drawn). Rust (`src-tauri/src/call_filing_host.rs`) owns every call's place and why; this draws:
//
//   the filing line   above a call's notes, in its conversation: where the call is and why, one
//                     press to change it (Change opens the list; That's right on Rich's guess).
//   Your calls        on RichBrief's page, every call with its company and the reason.
//   the call's page   a call in no company (held, or not a company call) lives in RichBrief: its
//                     line, the question card while one is open, and its notes.
//   Needs you         one row while a call's question is open, and the dot on RichBrief's icon.
//   the link          two of his companies in one call: the other company lists it, with a page
//                     that holds none of its content and two presses.
//
// With one company none of this is drawn anywhere (the round's first rule).
(function () {
  const bridge = window.RichBridge;
  if (!bridge) return;

  const svg = (cls, d) => '<svg class="' + cls + '" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + d + "</svg>";
  const I = {
    co: svg("cc-ico", '<path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'),
    none: svg("cc-ico cc-ico--none", '<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>'),
    held: svg("cc-ico", '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
    guess: svg("cc-ico", '<path d="M12 3l1.9 5.6 5.6 1.9-5.6 1.9L12 18l-1.9-5.6-5.6-1.9 5.6-1.9z"/>'),
    warn: svg("cc-ico", '<path d="M12 9v4"/><path d="M12 17h.01"/><path d="M10.3 3.9 2.4 17.5A2 2 0 0 0 4.1 20.5h15.8a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z"/>'),
    check: svg("cc-check", '<path d="M20 6 9 17l-5-5"/>'),
    back: svg("", '<path d="m15 18-6-6 6-6"/>'),
  };
  const esc = (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const $ = (id) => document.getElementById(id);

  let view = { multi: false, companies: [], calls: [] };
  const pending = new Map();   // call id -> where a press is moving it, until Rust says so
  const menus = new Set();     // call ids whose list is open
  let sheetCall = null;        // the call whose page is open in RichBrief
  let pointerCall = null;      // the call whose link page is open

  const call = (id) => view.calls.find((c) => c.id === id);
  const name = (id) => (id === "none" ? "RichBrief" : view.companies.find((c) => c.id === id)?.name || id);
  const placeOf = (c) => (c.state === "filed" ? c.company.id : c.state === "personal" ? "none" : "held");

  // ---- when ----
  function when(ms) {
    const d = new Date(ms), now = new Date();
    const day = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
    const time = d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
    const diff = Math.round((day(now) - day(d)) / 86400000);
    if (diff === 0) return "Today, " + time;
    if (diff === 1) return "Yesterday, " + time;
    return d.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" }) + ", " + time;
  }

  // ---- the list: his companies, then Not a company call ----
  function pickList(cls, current, held) {
    const o = (id, label, sub) => '<button type="button" role="option" class="' + cls + '-o" data-cc-pick="' + esc(id) + '" aria-selected="' + (id === current) + '">' +
      (id === "none" ? I.none : id === "held" ? I.held : I.co) + "<span><b>" + esc(label) + "</b>" + (sub ? "<small>" + esc(sub) + "</small>" : "") + "</span>" + I.check + "</button>";
    return view.companies.map((c) => o(c.id, c.name)).join("") + '<div class="' + cls + '-sep" role="presentation"></div>' +
      o("none", "Not a company call", "Stays in RichBrief, in no company") + (held ? o("held", "Decide after the call", "Rich files it or asks you once") : "");
  }

  // ---- the filing line ----
  function filedLine(c, old) {
    const moving = pending.get(c.id) || (c.moving && c.moving.id);
    const acts = (list) => '<div class="cc-filed-acts">' + list.map((a) => '<button type="button" class="desk-btn" data-cc-act="' + a[1] + '"' +
      (a[1] === "change" ? ' aria-haspopup="listbox" aria-expanded="' + menus.has(c.id) + '"' : "") + (moving ? " disabled" : "") + ">" + esc(a[0]) + "</button>").join("") + "</div>";
    let kind = "ok", icon = I.co, text, buttons = [["Change", "change"]], status = false;
    const linkNote = c.link ? " " + esc(c.link.name) + " has a link to this call, not a copy." : "";
    if (moving) {
      kind = "moving"; status = true; icon = '<span class="cc-pulse" aria-hidden="true"></span>';
      text = moving === "none" && c.company ? "Taking the whole call out of <b>" + esc(c.company.name) + "</b>…" : "Moving the whole call to <b>" + esc(name(moving)) + "</b>…";
    } else if (c.failed) {
      kind = "failed"; status = true; icon = I.warn; buttons = [["Try again", "retry"]];
      text = "<b>The call could not be moved.</b> All of it is still in " + esc(c.failed) + ".";
    } else if (c.state === "held") {
      kind = "held"; icon = I.held; buttons = [];
      text = "<b>Not filed yet.</b> Nothing from this call is in any company.";
    } else if (c.state === "personal") {
      kind = "none"; icon = I.none;
      text = "<b>Not a company call.</b> Kept here in RichBrief, in no company.";
    } else if (c.guess) {
      kind = "guess"; icon = I.guess; buttons = [["That’s right", "right"], ["Change", "change"]];
      text = '<span class="cc-tag">Rich’s guess</span>Filed under <b>' + esc(c.company.name) + "</b>. " + esc(c.reason) + linkNote;
    } else {
      text = "Filed under <b>" + esc(c.company.name) + "</b>. " + esc(c.reason) + linkNote;
    }
    const box = document.createElement("div");
    box.className = "cc-filed is-" + kind + (old ? " is-old" : "");
    box.dataset.ccCall = c.id;
    box.setAttribute("role", "group");
    box.setAttribute("aria-label", "Where this call is filed");
    box.innerHTML = icon + '<p class="cc-filed-t"' + (status ? ' role="status"' : "") + ">" + text + "</p>" + (buttons.length ? acts(buttons) : "") +
      (c.learned && !moving && !c.failed ? '<p class="cc-learn">' + esc(c.learned) + "</p>" : "") +
      (menus.has(c.id) && !moving ? '<div class="cc-menu" role="listbox" aria-label="Move the whole call to"><p class="cc-menu-h">Move the whole call to</p>' + pickList("cc-menu", placeOf(c), false) +
        '<p class="cc-menu-f">The recording, the transcript, the notes and what Rich learned from them all move. Nothing stays behind.</p></div>' : "");
    return box;
  }

  function onLine(event) {
    const box = event.target.closest(".cc-filed[data-cc-call]");
    if (!box) return;
    const c = call(box.dataset.ccCall);
    if (!c) return;
    const act = event.target.closest("[data-cc-act]")?.dataset.ccAct;
    const pick = event.target.closest("[data-cc-pick]")?.dataset.ccPick;
    if (act === "change") { menus.has(c.id) ? menus.delete(c.id) : menus.add(c.id); paintSlots(); paintSheet(); box.ownerDocument.querySelector('.cc-filed[data-cc-call="' + c.id + '"] [data-cc-pick][aria-selected="true"]')?.focus(); return; }
    if (act === "right") return run(() => bridge.invoke("call_filing_confirm", { call: c.id }));
    if (act === "retry") return move(c, pending.get(c.id) || c.lastTarget || placeOf(c));
    if (pick) {
      menus.delete(c.id);
      if (pick === placeOf(c)) { paintAll(); return; }   // a press on the current choice only closes it
      return move(c, pick);
    }
  }

  async function move(c, to) {
    c.lastTarget = to;
    pending.set(c.id, to);
    paintAll();   // "Moving…" in the same frame as the press
    try {
      apply(await bridge.invoke("call_filing_move", { call: c.id, to }));
      pending.delete(c.id);
      paintAll();
      await openWhereItLives(c.id);
    } catch (error) {
      pending.delete(c.id);
      await refresh();
    }
  }

  async function run(work) {
    try { apply(await work()); } catch (_) { await refresh(); }
  }

  // ---- the slot the timeline gives each of Rich's proactive lines ----
  function filedSlot(turnId) {
    const slot = document.createElement("div");
    slot.className = "cc-slot";
    slot.dataset.ccTurn = turnId;
    fillSlot(slot);
    return slot;
  }
  // What a line shows: it is drawn again only when this changes, so a refresh never replaces the
  // line, or its open list, under a press (the walk of 2026-12-10 lost a press that way).
  const shows = (c, extra) => JSON.stringify([c, menus.has(c.id), pending.get(c.id) || null, extra]);
  function fillSlot(slot) {
    const c = view.multi && view.calls.find((x) => (x.turns || []).includes(slot.dataset.ccTurn));
    if (!c) { slot.replaceChildren(); slot.dataset.ccShows = ""; return; }
    // The old week's notes in a series conversation keep their own line and their own Change.
    const newer = view.calls.some((x) => x !== c && x.thread && x.thread === c.thread && x.startsAt > c.startsAt);
    const key = shows(c, newer);
    if (slot.dataset.ccShows === key && slot.firstChild) return;
    slot.dataset.ccShows = key;
    slot.replaceChildren(filedLine(c, newer));
    // The line goes above the notes (round 146), whatever order the slot was appended in.
    const body = slot.parentElement?.querySelector(":scope > .tl-prose");
    if (body && slot.nextElementSibling !== body) body.before(slot);
  }
  function paintSlots() { for (const slot of document.querySelectorAll(".cc-slot[data-cc-turn]")) fillSlot(slot); }

  // ---- RichBrief's page: Your calls, and a call's own page ----
  const page = $("brief-page");
  let calls = null, sheet = null;
  if (page) {
    calls = document.createElement("section");
    calls.className = "cc-calls";
    calls.setAttribute("aria-labelledby", "cc-calls-h");
    calls.hidden = true;
    $("bp-act")?.insertAdjacentElement("afterend", calls);
    sheet = document.createElement("div");
    sheet.className = "cc-sheet";
    sheet.hidden = true;
    page.appendChild(sheet);
    calls.addEventListener("click", (e) => { const row = e.target.closest("[data-cc-row]"); if (row) openWhereItLives(row.dataset.ccRow); });
    // The filing line on the page is handled by the document's own listener, like every line:
    // handling it here too opened and closed Change in one press (review P2).
    sheet.addEventListener("click", (e) => {
      if (e.target.closest("[data-cc-back]")) closeSheet();
    });
  }

  function paintCalls() {
    if (!calls) return;
    calls.hidden = !view.multi || !view.calls.length;
    if (calls.hidden) { calls.replaceChildren(); return; }
    calls.innerHTML = '<h2 class="cc-calls-h" id="cc-calls-h">Your calls<span>Where each one was filed and why</span></h2>' + view.calls.map((c) => {
      const held = c.state === "held" && c.question;
      const co = c.state === "held"
        ? (held ? '<span class="cc-dot" aria-hidden="true"></span>Which company?' : I.held + "Not filed yet")
        : c.state === "personal" ? I.none + "Not a company call" : I.co + esc(c.company.name);
      const why = c.guess ? '<span><span class="cc-tag">Rich’s guess</span></span>' : "<span>" + esc((c.reason || "").replace(/\.$/, "")) + "</span>";
      return '<button type="button" class="cc-call' + (held ? " is-held" : "") + '" data-cc-row="' + esc(c.id) + '"><span class="cc-call-w">' + esc(when(c.startsAt)) + "</span><span><b>" +
        esc(c.title) + "</b>" + esc(c.noCalendar && !c.who ? "A call with no invitation" : c.who) + '</span><span class="cc-call-co"><b>' + co + "</b>" + (c.state === "held" ? "" : why) + "</span></button>";
    }).join("");
  }

  function paintSheet() {
    if (!sheet) return;
    const c = sheetCall && call(sheetCall);
    // Answered (here, on the panel or on his phone) or moved into a company: the app follows the
    // call to its conversation there (round 146, "After his answer").
    if (c && c.state === "filed" && c.thread && !page.hidden) {
      closeSheet();
      window.RichBriefOpenThread(c.thread).catch(() => {});
      return;
    }
    if (!c || c.state === "filed") { closeSheet(); return; }
    const key = shows(c, null);
    if (sheet.dataset.ccShows === key && !sheet.hidden) return;
    sheet.dataset.ccShows = key;
    page.classList.add("cc-on-sheet");
    sheet.hidden = false;
    sheet.replaceChildren();
    const head = document.createElement("div");
    head.innerHTML = '<button type="button" class="cc-back" data-cc-back>' + I.back + "RichBrief</button>";
    sheet.append(head.firstChild);
    const h = document.createElement("h2");
    h.textContent = c.title;
    h.tabIndex = -1;
    sheet.append(h);
    const meta = document.createElement("p");
    meta.className = "cc-sheet-meta";
    meta.textContent = when(c.startsAt) + (c.who ? " · " + c.who : "");
    sheet.append(meta, filedLine(c, false));
    if (c.question && window.RichQuestions) {
      const row = window.RichQuestions.render(c.question, { showIdentity: () => false, showAvatar: () => false });
      sheet.append(row);
    }
    if (c.notes) {
      const notes = document.createElement("div");
      notes.className = "tl-prose";
      window.RichTimeline?.renderMarkdownInto(notes, c.notes, null, {});
      sheet.append(notes);
    }
  }

  function openSheet(id) {
    sheetCall = id;
    window.RichNavRail?.showPage?.("brief");
    paintSheet();
    sheet?.querySelector("h2")?.focus({ preventScroll: true });
  }
  function closeSheet() {
    sheetCall = null;
    if (!sheet) return;
    sheet.hidden = true;
    sheet.dataset.ccShows = "";
    sheet.replaceChildren();
    page.classList.remove("cc-on-sheet");
  }

  async function openWhereItLives(id) {
    const c = call(id);
    if (!c) return;
    hidePointer();
    if (c.state === "filed" && c.thread) {
      closeSheet();
      try { await window.RichBriefOpenThread(c.thread); } catch (_) {}
      return;
    }
    openSheet(id);
  }

  // ---- Needs you, the dot, and the link in the other company ----
  function railRow(title, sub, onClick, active) {
    const li = document.createElement("li");
    li.className = "nav-thread-item cc-needs-row";
    li.innerHTML = '<div class="nav-thread-row chat-list-row' + (active ? " is-active" : "") + '"><button type="button" class="nav-thread chat-list-row-button" title="' + esc(title) + '"' +
      (active ? ' aria-current="true"' : "") + '><span class="nav-thread-title">' + esc(title) + '</span><span class="chat-list-sub cc-rail-sub">' + esc(sub) + "</span></button></div>";
    li.querySelector("button").addEventListener("click", onClick);
    return li;
  }
  function needsRows() {
    if (!view.multi) return [];
    return view.calls.filter((c) => c.state === "held" && c.question)
      .map((c) => railRow(c.title, "RichBrief · Which company?", () => openSheet(c.id), sheetCall === c.id && !page?.hidden));
  }
  function linkRows(entity) {
    if (!view.multi) return [];
    return view.calls.filter((c) => c.state === "filed" && c.link && c.link.id === entity)
      .map((c) => railRow(c.title, "In " + c.company.name, () => showPointer(c.id), pointerCall === c.id));
  }
  function asking() { return view.multi && view.calls.some((c) => c.state === "held" && c.question); }

  const pointer = document.createElement("section");
  pointer.id = "cc-pointer";
  pointer.className = "pane-view";
  pointer.hidden = true;
  $("composer-zone")?.insertAdjacentElement("beforebegin", pointer);
  pointer.addEventListener("click", async (e) => {
    const c = pointerCall && call(pointerCall);
    const act = e.target.closest("[data-cc-act]")?.dataset.ccAct;
    if (!c || !act) return;
    if (act === "open") return openWhereItLives(c.id);
    if (act === "here") { const to = c.link.id; hidePointer(); return move(c, to); }
  });
  function showPointer(id) {
    const c = call(id);
    if (!c || !c.link) return;
    pointerCall = id;
    window.RichNavRail?.showPage?.("chats");
    pointer.innerHTML = '<div class="pane-inner"><h1 class="pane-title">' + esc(c.title) + '</h1><p class="pane-line">' + esc(when(c.startsAt)) + (c.who ? " · " + esc(c.who) : "") + "</p>" +
      '<p class="pane-line"><b>This call lives in ' + esc(c.company.name) + ".</b> " + esc(c.link.name) + " was part of it, so it is listed here. Nothing from the call is kept in " + esc(c.link.name) + ".</p>" +
      '<div class="cc-acts"><button type="button" class="desk-btn desk-btn--primary" data-cc-act="open">Open it in ' + esc(c.company.name) + '</button><button type="button" class="desk-btn" data-cc-act="here">Move it to ' + esc(c.link.name) + "</button></div></div>";
    pointer.hidden = false;
    document.body.classList.add("cc-pointer-open");
    railChanged();
  }
  function hidePointer() {
    if (pointer.hidden) return;
    pointer.hidden = true;
    pointerCall = null;
    document.body.classList.remove("cc-pointer-open");
    railChanged();
  }
  // Any other conversation opened from the sidebar puts the link page away.
  document.addEventListener("click", (e) => {
    if (e.target.closest(".nav-thread") && !e.target.closest(".cc-needs-row")) hidePointer();
  }, true);

  function railChanged() { document.dispatchEvent(new Event("richos-call-filing-changed")); }

  // ---- Oldest open question (⌘J) reaches a held call's question ----
  function openQuestion() {
    const c = view.multi && view.calls.find((x) => x.state === "held" && x.question);
    if (!c) return false;
    openSheet(c.id);
    requestAnimationFrame(() => sheet?.querySelector(".question-card button")?.focus());
    return true;
  }

  // ---- state ----
  function apply(next) {
    if (!next || typeof next !== "object") return;
    view = next;
    paintAll();
  }
  function paintAll() {
    paintSlots();
    paintCalls();
    if (sheetCall) paintSheet();
    if (pointerCall) { const c = call(pointerCall); if (!c || !c.link) hidePointer(); }
    const dot = $("nr-brief-dot");
    if (dot && asking()) dot.hidden = false;
    railChanged();
    document.dispatchEvent(new Event("richos-questions-changed"));
  }
  async function refresh() {
    try { apply(await bridge.invoke("call_filing_state")); } catch (_) {}
  }

  document.addEventListener("click", onLine);
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Escape" || !menus.size) return;
    menus.clear();
    paintAll();
  });
  // A press outside an open list closes it.
  document.addEventListener("pointerdown", (e) => {
    if (menus.size && !e.target.closest(".cc-filed")) { menus.clear(); paintAll(); }
  });
  if (bridge.listen) {
    bridge.listen("call-filing", () => refresh());
    bridge.listen("call-filing-open", (event) => {
      const id = event && event.payload !== undefined ? event.payload : event;
      refresh().then(() => openWhereItLives(id));
    });
    bridge.listen("rich://chat-list-changed", () => refresh());
  }
  refresh();

  window.RichCallFiling = { filedSlot, needsRows, linkRows, asking, openQuestion, refresh, openWhereItLives };
})();
