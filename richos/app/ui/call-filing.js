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
// Filing controls stay hidden with one company. Recording history is available to everyone.
(function () {
  const bridge = window.RichBridge;
  if (!bridge) return;

  const svg = (cls, d) => '<svg class="' + cls + '" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + d + "</svg>";
  const I = {
    search: svg("cc-ico", '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>'),
    x: svg("cc-ico", '<path d="M18 6 6 18M6 6l12 12"/>'),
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
    if (window.RichRedraw.defer(slot, () => fillSlot(slot))) return;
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
  const editor = $("cc-editor"), choices = $("cc-choices"), settings = $("cc-preferences");
  let settingsScroll = 0;
  function showSettings(show) {
    if (show) {
      settingsScroll = list?.scrollTop || 0;
      settings.dispatchEvent(new Event("richbrief-preferences"));
    }
    $("page-crumb").textContent = show ? "RichBrief · Settings" : "RichBrief";
    settings.hidden = !show;
    page.classList.toggle("cc-configuring", show);
    if (show) settings.querySelector("h2").focus({preventScroll:true});
    else {
      if (list) list.scrollTop = settingsScroll;
      drawRows();
      $("cc-settings").focus({preventScroll:true});
    }
    page.scrollTop = 0;
  }
  if (page) {
    $("cc-settings").onclick = () => showSettings(true);
    $("cc-return").onclick = () => showSettings(false);
    calls = document.createElement("section");
    calls.className = "cc-calls";
    calls.setAttribute("aria-labelledby", "cc-calls-h");
    calls.hidden = true;
    settings.before(calls);
    sheet = document.createElement("div");
    sheet.className = "cc-sheet";
    sheet.hidden = true;
    page.appendChild(sheet);
    calls.addEventListener("click", (e) => {
      if (e.target.closest("[data-cc-reload]")) return loadHistory();
      const button = e.target.closest("[data-index]");
      const row = button && displayed[Number(button.dataset.index)];
      if (row) openSheet(row.id, row);
    });
    new ResizeObserver(drawRows).observe(calls);
    // The filing line on the page is handled by the document's own listener, like every line:
    // handling it here too opened and closed Change in one press (review P2).
    sheet.addEventListener("click", (e) => {
      if (e.target.closest("[data-cc-back]")) closeSheet();
      if (e.target.closest("[data-cc-read]")) {
        sheet.dataset.ccShows = "";
        loadHistory().then(paintSheet);
      }
    });
  }

  // The rail still uses filing records. Read older calls only on the RichBrief
  // page, without asking for any note bodies on startup or on a chat refresh.
  let historyFailed = false, nextAgenda;
  let history = null, listRequest = 0, detailRequest = 0, selected = null;
  const dayFormat = new Intl.DateTimeFormat("en-US", { weekday: "long", month: "long", day: "numeric", year: "numeric" });
  const timeFormat = new Intl.DateTimeFormat("en-US", { hour: "numeric", minute: "2-digit" });
  const timeRange = c => timeFormat.format(c.startsAt) + (c.endsAt > c.startsAt ? " to " + timeFormat.format(c.endsAt) : "");
  const shortDay = new Intl.DateTimeFormat("en-US", { month:"short", day:"numeric" });
  const localDay = new Intl.DateTimeFormat("en-US", { weekday:"long", month:"long", day:"numeric" });
  function rowTime(c) {
    const start = timeFormat.format(c.startsAt);
    if (c.gap === "private" || !(c.endsAt > c.startsAt)) return start;
    const end = timeFormat.format(c.endsAt);
    return (start.slice(-2) === end.slice(-2) ? start.slice(0, -3) : start) + "-" + end;
  }
  const homeLabel = c => c.companyName || (c.personal ? "Not a company call" : "Not filed yet");
  function statusOf(c) {
    if (!c.endsAt) return "Recording started";
    if (c.writing) return "Notes being written";
    if (c.missing && c.missing === c.recordings) return c.failed ? "No transcript" : "Transcript unavailable";
    if (c.missing) return "Partial transcript";
    if (c.interrupted) return "Check recording";
    return c.ready ? "Notes ready" : c.failed ? "Notes failed" : "Notes pending";
  }

  function gapRow(c) {
    const row = { ...c, id: "unrecorded:" + c.startsAt, title: "Call" };
    if (c.gap === "private") row.title = "Private";
    if (c.gap === "unanswered") {
      row.title = c.app ? "Call in " + c.app : "Call";
      row.detail = "Not recorded. " + (c.calendarTitle ? "On your calendar then: " + c.calendarTitle + "." : "No matching calendar entry available.");
    }
    if (c.gap === "unknown") row.detail = "Nothing says why. A calendar entry alone proves nothing.";
    if (c.gap === "failed") row.detail = "No saved audio could be verified.";
    return row;
  }

  function rowState(c) {
    if (c.gap === "private") return ["gap", "no notes, your choice"];
    if (c.gap === "unanswered") return ["gap", "prompt not answered"];
    if (c.gap === "unknown") return ["gap", "no notes, reason not known"];
    if (c.gap === "failed") return ["bad", "recording failed at " + timeFormat.format(c.endsAt)];
    if (c.onCalendar) return ["sched", "on your calendar"];
    if (c.live) return ["live", "recording now"];
    if (c.breaks?.length) {
      const [end, resumed] = c.breaks.at(-1);
      return resumed ? ["part", "partial · stopped at " + timeFormat.format(end)] :
        ["bad", "recording failed at " + timeFormat.format(end)];
    }
    if (!c.endsAt) return ["gap", "recording started"];
    if (c.writing && !c.interrupted) return ["live", "notes being written"];
    if (c.missing && c.missing === c.recordings) return ["bad", "saved · no transcript"];
    if (c.missing) return ["part", "partial transcript"];
    if (c.interrupted) return ["part", "check recording"];
    if (c.failed) return ["bad", "notes failed"];
    return c.ready ? ["ok", "complete"] : ["gap", "notes pending"];
  }

  function showReadProblem(parent, message, detail = false) {
    const alert = document.createElement("p");
    alert.setAttribute("role", "status");
    alert.textContent = message + " ";
    const retry = document.createElement("button");
    retry.type = "button";
    retry.className = "bp-btn";
    retry.textContent = "Try again";
    retry.setAttribute(detail ? "data-cc-read" : "data-cc-reload", "");
    alert.append(retry);
    parent.append(alert);
  }

  let filter = "", term = "", results = null, searching = false, searchFailure = false;
  let queryTicket = 0, queryTimer, unmatched = false;
  let earlier = null, promptNumber = null, earlierReason = null;
  const matchesFilter = c => !filter || (filter === "!gaps" ? !c.ready || c.interrupted || c.missing > 0 : c.companyId === filter);
  const resultKey = c => JSON.stringify([c.companyId, c.id]);
  function visibleRows() {
    const rows = history.rows.filter(c => matchesFilter(c) &&
      (!earlier || (c.companyId === filter && earlier.has(c.id) && !c.personal)) && (!term.trim() || results?.has(resultKey(c))));
    if (!earlier && filter !== "!gaps" && !searching && !unmatched && !searchFailure) {
      const words = term.toLowerCase().trim().split(/\s+/);
      for (const c of history.agenda || []) {
        const text = [c.title, c.companyName, c.invited, dayFormat.format(c.startsAt)].join(" ").toLowerCase();
        if (matchesFilter(c) && words.every(w => text.includes(w))) rows.push(c);
      }
    }
    // Unrecorded intervals have no company. Never infer one from an invitation.
    if (!earlier && !term.trim() && (!filter || filter === "!gaps")) rows.push(...history.gaps);
    // Newest day first, with each day's meetings in the order they happen.
    // The history itself stays newest first for preparation and coverage.
    const days = new Map(rows.map(c => [c, new Date(c.startsAt).setHours(0,0,0,0)]));
    return rows.sort((a,b) => days.get(b) - days.get(a) || a.startsAt - b.startsAt);
  }

  function changeSearch(next, nextFilter, immediate = false, refreshing = false) {
    const start = performance.now();
    term = next;
    filter = nextFilter;
    clearTimeout(queryTimer);
    const ticket = ++queryTicket;
    // Keep matching rows until a background re-read of the same search
    // finishes. New terms and filters must clear the old results at once.
    searching = !!term.trim();
    if (!refreshing) {
      results = null;
      if (list) list.scrollTop = 0;
    }
    unmatched = searchFailure = false;
    drawn = null;
    paintCalls();
    if (!searching) return;
    queryTimer = setTimeout(async () => {
      try {
        const reply = await bridge.invoke("call_history_search", { query: term.trim(), company: filter && filter !== "!gaps" ? filter : null });
        if (ticket !== queryTicket || !history || page.hidden) return;
        unmatched = !!reply.unmatched;
        results = new Map(reply.rows.map(r => [resultKey(r), r]));
        searchFailure = !!reply.unavailable;
      } catch (_) {
        if (ticket !== queryTicket || !history || page.hidden) return;
        results = null;
        searchFailure = true;
      }
      searching = false;
      drawn = null;
      paintCalls();
      if (!searchFailure && !unmatched) requestAnimationFrame(() => {
        if (ticket !== queryTicket || sheetCall || page.hidden) return;
        bridge.invoke("call_history_rendered", {
          rows: displayed.length, elapsedMs: Math.round(performance.now() - start), search: true
        }).catch(() => {});
      });
    }, immediate ? 0 : 120);
  }

  function companyCoverage(company) {
    const rows = history.rows.filter(r => r.companyId === company && !r.personal && r.endsAt);
    const full = rows.filter(r => r.missing === 0 && !r.interrupted).length;
    const partial = rows.filter(r => (r.interrupted || r.missing > 0) && r.missing < r.recordings).length;
    const missing = rows.filter(r => r.missing === r.recordings).length;
    const label = history.companies.find(c => c.id === company).name;
    const date = t => new Date(t).toLocaleDateString(undefined, { month:"short", day:"numeric", year:"numeric" });
    const period = rows.length ? date(rows.at(-1).startsAt) + " to " + date(rows[0].startsAt) : "";
    // These intervals have no reliable company. Count across the displayed
    // period only and never expose a private timestamp, title or person.
    const gaps = rows.length ? history.gaps.filter(g =>
      g.startsAt >= new Date(rows.at(-1).startsAt).setHours(0,0,0,0) &&
      g.startsAt <= new Date(rows[0].startsAt).setHours(23,59,59,999)) : [];
    const unknown = history.gapStatusUnavailable || !rows.length;
    const other = [];
    if (!unknown && gaps.length) {
      for (const [kind,label] of [["private","private"], ["unknown","reason unknown"],
        ["unanswered","prompt unanswered"], ["failed","recording failed"]]) {
        const n = gaps.filter(g => g.gap === kind).length;
        if (n) other.push(n + " " + label);
      }
    }
    const limit = other.length ? "Unrecorded calls in this period, company unknown: " + other.join(", ") :
      "Calls with no recording are not counted here.";
    const counts = ["Transcripts at the time of your question", full + " available",
      partial + " partial or flagged", missing + " missing", history.unavailable && "List incomplete",
      "Number actually searched unknown", limit].filter(Boolean).join(" · ");
    return { counts, full: [label, period, counts].filter(Boolean).join(" · ") };
  }

  function openRelated(company, query = "") {
    if (typeof company !== "string" || !company.trim() || company === "!gaps" || typeof query !== "string") return false;
    leaveHistory();
    filter = company;
    term = query;
    page.scrollTop = 0;
    if (page.hidden) window.RichNavRail.showPage("brief");
    else loadHistory();
    return true;
  }

  function askFromHistory(parent, host) {
    const ask = document.createElement("button");
    ask.type = "button";
    ask.className = "bp-btn cc-ask";
    ask.textContent = "Ask Rich";
    host.append(ask);
    ask.onclick = () => {
      const form = document.createElement("form");
      form.className = "cc-question";
      const destination = document.createElement("select");
      destination.setAttribute("aria-label", "Company for this question");
      const current = filter && filter !== "!gaps" ? filter : "";
      const choices = history.companies || [];
      destination.append(new Option("Choose a company", ""));
      for (const c of choices) destination.append(new Option(c.name, c.id));
      destination.value = current || (choices.length === 1 ? choices[0].id : "");
      const text = document.createElement("input");
      text.type = "text";
      text.id = "cc-question-text";
      text.autocomplete = "off";
      text.placeholder = "Ask about these calls";
      text.setAttribute("aria-label", text.placeholder);
      text.value = term.trim();
      const submit = document.createElement("button");
      submit.type = "submit";
      submit.className = "desk-btn";
      submit.id = "cc-send-question";
      submit.textContent = "Send";
      const cancel = document.createElement("button");
      cancel.type = "button";
      cancel.className = "desk-btn";
      cancel.textContent = "Cancel";
      cancel.onclick = () => {
        form.remove();
        parent.querySelector("input").disabled = false;
        if (clear) clear.disabled = false;
        parent.classList.remove("cc-asking");
        drawAsk();
        const currentAsk = calls.querySelector(".cc-ask");
        if (currentAsk && !currentAsk.hidden) currentAsk.focus();
        else $("cc-query")?.focus();
      };
      const sync = () => { submit.disabled = !destination.value || !text.value.trim(); };
      text.oninput = destination.onchange = sync;
      sync();
      const status = document.createElement("p");
      status.setAttribute("role", "status");
      form.append(destination, text, submit, cancel, status);
      form.onsubmit = async e => {
        e.preventDefault();
        if (submit.disabled || !form.isConnected) return;
        const company = destination.value;
        if (!choices.some(c => c.id === company) || (current && company !== current)) return;
        text.disabled = submit.disabled = cancel.disabled = destination.disabled = true;
        status.textContent = "Opening conversation…";
        try {
          await window.RichBriefAsk(company, text.value.trim(), term, companyCoverage(company),
            () => form.isConnected && !page.hidden && !!history?.companies?.some(c => c.id === company));
        } catch (_) {
          if (!form.isConnected) return;
          status.textContent = "This question could not be sent. Try again.";
          text.disabled = submit.disabled = cancel.disabled = false;
          destination.disabled = !!current;
        }
      };
      destination.disabled = !!current;
      parent.querySelector("input").disabled = true;
      const clear = parent.querySelector(".cc-clear");
      if (clear) clear.disabled = true;
      parent.classList.add("cc-asking");
      ask.hidden = true;
      parent.append(form);
      drawAsk();
      if (!destination.value) destination.focus();
      else text.focus();
    };
  }

  function searchField() {
    const field = document.createElement("div");
    field.className = "cc-search";
    const input = document.createElement("input");
    input.type = "text";
    input.autocomplete = "off";
    input.spellcheck = false;
    input.placeholder = "Search your calls: a person, a company, a word or a date";
    input.setAttribute("aria-label", "Search your calls");
    input.id = "cc-query";
    input.oninput = e => { if (!e.isComposing) changeSearch(input.value, filter); };
    input.oncompositionend = () => { if (input.isConnected) changeSearch(input.value, filter); };
    input.onkeydown = e => {
      if (e.key === "Escape" && input.value) {
        e.preventDefault();
        e.stopPropagation();
        changeSearch("", filter);
      }
      if (e.key === "ArrowDown") list?.querySelector("button")?.focus();
    };
    field.innerHTML = I.search;
    field.append(input);
    return field;
  }

  function drawAsk(host = calls) {
    const ask = host.querySelector(".cc-ask");
    if (!ask) return;
    const asking = !!editor.querySelector(".cc-question");
    ask.hidden = asking;
    host.querySelector(".cc-empty")?.toggleAttribute("hidden", asking);
    if (asking) return;
    const actions = host.querySelector(".cc-empty div");
    ask.textContent = actions && term.trim() ? "Ask Rich instead" : "Ask Rich";
    const result = host.querySelector(".cc-earlier-options");
    if (actions) actions.append(ask);
    else if (result) result.append(ask);
    else ask.hidden = true;
  }

  // Invitation names can disambiguate a search. Never identify a speaker
  // or transfer the query to another company when a name is selected.
  function peopleForSearch(parent, rows) {
    const tokens = term.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(t => t.length >= 2);
    if (!tokens.length) return;
    const matched = new Set(rows);
    const people = new Map();
    for (const row of history.rows) {
      if (!row.companyId || row.personal || !matchesFilter(row) || (earlier && !earlier.has(row.id))) continue;
      for (const name of new Set(row.people || [])) {
        const key = JSON.stringify([row.companyId, name]);
        if (!people.has(key)) people.set(key, {name, company:row.companyName, id:row.companyId, count:0, hits:0});
        const person = people.get(key);
        person.count++;
        if (matched.has(row)) person.hits++;
      }
    }
    const options = [...people.values()];
    const direct = options.filter(p => p.hits && tokens.some(t => p.name.toLowerCase().includes(t)))
      .sort((a,b) => b.hits - a.hits).slice(0,4);
    if (!direct.length) return;
    const group = document.createElement("div");
    group.className = "cc-people";
    group.setAttribute("role", "group");
    group.setAttribute("aria-label", "People these words match");
    const nearby = name => {
      const parts = name.toLowerCase().trim().split(/\s+/);
      return parts.length > 1 && parts.at(-1).length >= 5 ? parts[0] + " " + parts.at(-1).slice(0,5) : null;
    };
    const near = !filter && direct.length < 3 ? options.filter(p => !direct.includes(p) && nearby(p.name) &&
      direct.some(m => m.name !== p.name && nearby(m.name) === nearby(p.name))).slice(0,4 - direct.length) : [];
    for (const person of direct.concat(near)) {
      const other = near.includes(person);
      const button = document.createElement("button");
      button.type = "button";
      button.dataset.company = person.id;
      button.className = "cc-person" + (other ? " is-near" : "");
      const n = other ? person.count : person.hits;
      button.innerHTML = (other ? "<small>Similar name</small>" : "") + "<b>" + esc(person.name) + "</b><span>" +
        esc(person.company) + " · " + n + (n === 1 ? " call" : " calls") + "</span>";
      button.onclick = () => {
        if (editor.querySelector(".cc-question")) return $("cc-question-text")?.focus();
        changeSearch(person.name, filter || person.id, true);
        $("cc-query").focus();
      };
      group.append(button);
    }
    parent.append(group);
  }

  function drawSearch(parent, rows) {
    const count = rows.length;
    // Keep the editor mounted through each keystroke, delayed result and
    // refresh. Replacing even a focused input breaks composition and undo.
    const field = editor.querySelector(".cc-search") || searchField();
    if (!field.parentElement) {
      editor.append(field);
      if (!sheetCall && !promptNumber && !page.hidden && settings.hidden &&
          (document.activeElement === $("nr-brief") || document.activeElement === $("bp-title") || document.activeElement === document.body)) {
        $("cc-query").focus({preventScroll:true});
      }
    }
    const input = field.querySelector("input");
    if (input.value !== term) input.value = term;
    const prior = field.querySelector(".cc-clear");
    if (!term) prior?.remove();
    if (term && !prior) {
      const clear = document.createElement("button");
      clear.className = "cc-clear";
      clear.type = "button";
      clear.setAttribute("aria-label", "Clear search");
      clear.innerHTML = I.x;
      clear.onclick = () => { changeSearch("", filter); input.focus(); };
      input.after(clear);
    }
    const filters = [];
    const companies = new Map(history.rows.concat(history.agenda || []).filter(r => r.companyId).map(r => [r.companyId, r.companyName]));
    const choice = (id, name) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "cc-filter";
      button.textContent = name;
      button.setAttribute("aria-pressed", String(filter === id));
      button.onclick = () => {
        if (editor.querySelector(".cc-asking")) {
          editor.querySelector(".cc-question select")?.focus();
          return;
        }
        earlier = promptNumber = earlierReason = null;
        changeSearch(term, id, true);
        page.querySelector('.cc-filters [aria-pressed="true"]')?.focus({preventScroll:true});
      };
      button.dataset.filterId = id;
      filters.push(button);
    };
    choice("", "All calls");
    for (const [id,name] of companies) choice(id, name);
    choice("!gaps", "Without full notes");
    window.RichRedraw.rows(choices, filters, button => button.dataset.filterId, paintCalls);
    if (history.companies?.length) askFromHistory(field, parent);
    if (searching) {
      const status = document.createElement("p");
      status.setAttribute("role","status");
      status.textContent = "Searching calls…";
      parent.append(status);
    } else if (searchFailure) {
      const failure = document.createElement("p");
      failure.setAttribute("role","status");
      failure.textContent = "Some calls could not be searched. ";
      const retry = document.createElement("button");
      retry.type = "button";
      retry.className = "desk-btn cc-search-retry";
      retry.textContent = "Try again";
      retry.onclick = () => changeSearch(term, filter, true);
      failure.append(retry);
      parent.append(failure);
    } else if (count && term.trim()) {
      const status = document.createElement("p");
      status.className = "cc-res";
      status.setAttribute("role","status");
      status.innerHTML = "<b>" + count.toLocaleString("en-US") + (count === 1 ? " call" : " calls") +
        "</b> for “" + esc(term.trim()) + "”" + (!filter && companies.size > 1 ? ", across your companies" : "") + ".";
      parent.append(status);
      peopleForSearch(parent, rows);
    } else if (!count && !((promptNumber || earlierReason) && !term.trim())) {
      const empty = document.createElement("section");
      empty.setAttribute("role", "status");
      empty.className = "cc-empty";
      if (unmatched) empty.textContent = "Close the quotation marks in your search.";
      else {
        const label = term.trim() ? "No calls match “" + term.trim() + "”." :
          history.rows.length ? "No calls in this view." : "No recorded calls yet.";
        empty.innerHTML = "<h2>" + esc(label) + "</h2>" +
          (term.trim() ? "<p>Typed search looks at titles, people, dates and the notes’ own words. Rich can look for the idea instead.</p>" : "") +
          "<div></div>";
        if (term.trim() || filter) {
          const reset = document.createElement("button");
          reset.type = "button";
          reset.className = "bp-btn bp-btn-gold";
          reset.textContent = term.trim() ? "Clear search" : "Show all calls";
          reset.onclick = () => {
            if (!term.trim()) earlier = promptNumber = earlierReason = null;
            changeSearch("", term.trim() ? filter : "");
            input.focus();
          };
          empty.querySelector("div").append(reset);
        }
      }
      parent.append(empty);
    }
    drawAsk(parent);
  }

  let askSaved = false;
  let paletteHit = null, returnFromPalette = null, returnLabel = "";
  // A prompt supplies logical call IDs. Read the current company and
  // order from history even when the list is already open. An empty
  // selection must never broaden to all of the company's calls.
  function openEarlier(company, ids, prompt = null) {
    if (prompt != null && (!Number.isSafeInteger(prompt) || prompt <= 0)) return false;
    if ((prompt === null && (typeof company !== "string" || !company.trim() || company === "!gaps")) ||
        !Array.isArray(ids) || !ids.every(id => typeof id === "string" && id)) return false;
    leaveHistory();
    promptNumber = prompt;
    earlier = new Set(ids);
    filter = company;
    page.scrollTop = 0;
    if (page.hidden) window.RichNavRail.showPage("brief");
    else loadHistory();
    return true;
  }

  function earlierOptions(parent, count) {
    if (!promptNumber && !earlierReason) return;
    const reason = earlierReason || (!earlier.size || (!count && !term.trim()) ? "The earlier calls are no longer available." : "");
    const options = document.createElement("div");
    options.className = "cc-earlier-options";
    if (reason) {
      const line = document.createElement("p");
      line.setAttribute("role","status");
      line.textContent = reason;
      options.append(line);
      const find = document.createElement("button");
      find.type = "button";
      find.className = "desk-btn";
      find.textContent = "Find earlier calls";
      find.onclick = () => {
        if (editor.querySelector(".cc-asking")) return $("cc-question-text")?.focus();
        earlier = promptNumber = earlierReason = null;
        changeSearch("", filter, true);
        $("cc-query").focus();
      };
      options.append(find);
    }
    if (!reason && !term.trim()) {
      const line = document.createElement("p");
      const last = history.rows.find(r => r.companyId === filter && earlier.has(r.id) && !r.personal);
      const title = document.createElement("b");
      title.textContent = history.earlier?.title || last?.companyName || "";
      line.append(title, (title.textContent ? " · " : "") + count +
        (count === 1 ? " earlier recording" : " earlier recordings") + (last ? ", last " + localDay.format(last.startsAt) : "") + ".");
      options.append(line);
      if (history.earlier?.preparation) {
        const status = document.createElement("p");
        status.setAttribute("role","status");
        status.textContent = history.earlier.preparation;
        options.append(status);
      }
    }
    if (promptNumber && history.companies?.length) {
      const question = document.createElement("button");
      question.type = "button";
      question.className = "desk-btn";
      question.textContent = "What might blindside me?";
      question.onclick = () => {
        if (editor.querySelector(".cc-asking")) return $("cc-question-text")?.focus();
        // Use dates from the matched rows. An organizer controls the title,
        // so it must not become a user instruction sent to Rich.
        const dates = reason ? [] : history.rows.filter(r => r.companyId === filter && !r.personal && earlier.has(r.id))
          .slice(0, 3).map(r => dayFormat.format(r.startsAt) + " at " + timeFormat.format(r.startsAt));
        const text = dates.length ? "What might blindside me in my next meeting? Start with our earlier calls on " +
          dates.join(", ") + ". Check later decisions across this company too." : "What might blindside me?";
        const company = filter, prompt = promptNumber;
        if (company && dates.length) {
          question.disabled = true;
          window.RichBriefAsk(company, text, "", companyCoverage(company),
            () => question.isConnected && !page.hidden && filter === company && prompt === promptNumber)
            .catch(() => { if (question.isConnected) { question.disabled = false; edit(); } });
        } else edit();
        // Without a reliable match, ask the CEO to supply the missing topic or company.
        function edit() {
          calls.querySelector(".cc-ask")?.click();
          const input = $("cc-question-text");
          if (input) {
            input.value = text;
            input.dispatchEvent(new Event("input"));
            if (company) input.focus();
          }
        }
      };
      options.append(question);
    }
    parent.append(options);
    if (reason && !term.trim()) {
      const ask = parent.querySelector(".cc-ask");
      if (ask) {
        options.append(ask);
        ask.hidden = !!editor.querySelector(".cc-question");
      }
    }
  }

  function openSearchHit(hit, back, label = "Search") {
    returnLabel = label;
    paletteHit = hit;
    returnFromPalette = back;
    if (page.hidden) window.RichNavRail.showPage("brief");
    else loadHistory();
  }

  async function loadHistory() {
    if (window.RichRedraw.defer(calls, loadHistory)) return;
    if (!calls || page.hidden) return;
    historyFailed = false;
    const request = ++listRequest;
    ++queryTicket;
    clearTimeout(queryTimer);
    const started = performance.now();
    if (!history) {
      calls.hidden = false;
      calls.innerHTML = '<p role="status">Loading calls…</p>';
    }
    try {
      const prompt = promptNumber;
      const next = await bridge.invoke("call_history_rows", {prompt});
      if (request !== listRequest) return;
      if (window.RichRedraw.defer(calls, loadHistory)) return;
      if (!next?.rows) throw Error();
      next.gaps = (next.gaps || []).map(gapRow);
      if (askSaved && !next.companies?.some(c => c.id === filter)) filter = "";
      if (prompt && prompt === promptNumber && next.earlier?.expired && history?.earlier &&
          (!filter || next.companies?.some(c => c.id === filter))) {
        // The CEO may be reading a passage when Take Notes retires the
        // prompt. Keep the existing company filter and selection, but drop
        // the pre-call action. Recheck each row against its current home.
        promptNumber = null;
        earlier = new Set(next.rows.filter(c => c.companyId === filter && !c.personal && earlier.has(c.id))
          .map(c => c.id));
      } else if (prompt && prompt === promptNumber) {
        const match = next.earlier;
        if (!Array.isArray(match?.ids)) throw Error();
        const destination = next.companies?.some(c => c.id === match.company) ? match.company : "";
        if (destination !== filter && history) {
          // A choice on the prompt must never carry a draft or search to a new company.
          term = "";
          results = null;
          editor.replaceChildren();
          if (selected) closeSheet();
        }
        filter = destination;
        earlierReason = match.reason || null;
        earlier = new Set(filter && !earlierReason ? match.ids : []);
      }
      history = next;
      if (!settings.hidden) settings.dispatchEvent(new Event("richbrief-preferences"));
      clearTimeout(nextAgenda);
      // The page can stay open all day. Expire invitations at their start
      // even if the next sync finds no revisions. Never infer attendance.
      const expiry = Math.min(...(next.agenda || []).filter(c => c.onCalendar).map(c => c.startsAt));
      const midnight = new Date().setHours(24, 0, 0, 0);
      nextAgenda = setTimeout(() => {
        if (!page.hidden) loadHistory();
      }, Math.max(1000, Math.min(expiry, midnight) - Date.now() + 1));
      if (term.trim()) changeSearch(term, filter, true, true);
      if (paletteHit) {
        const row = history.rows.find(c => resultKey(c) === resultKey(paletteHit));
        const passage = paletteHit.passage;
        paletteHit = null;
        if (row) openSheet(row.id, row, passage);
        else {
          returnFromPalette = null;
          history.unavailable = (history.unavailable || 0) + 1;
        }
      }
      if (selected) {
        const current = (selected.gap ? history.gaps : history.rows).find(c => c.id === selected.id && c.companyId === selected.companyId);
        if (!current) closeSheet();
        else if (JSON.stringify(current) !== JSON.stringify(selected)) {
          selected = current;
          paintSheet();
        }
      }
      paintCalls();
      if (sheetCall) paintSheet();
      else if (list?.querySelector(".cc-call")) {
        // Includes IPC, the host scan and mounting the first buttons. The next
        // frame is a rendering opportunity, not proof of pixels on screen.
        requestAnimationFrame(() => {
          if (request !== listRequest || sheetCall || page.hidden) return;
          bridge.invoke("call_history_rendered", {
            rows: next.rows.length, elapsedMs: Math.round(performance.now() - started),
          }).catch(() => {});
        });
      }
    } catch (_) {
      if (request !== listRequest) return;
      if (window.RichRedraw.defer(calls, loadHistory)) return;
      history = null;
      drawn = null;
      list = null;
      historyFailed = true;
      if (selected) closeSheet();
      else if (sheetCall) paintSheet();
      calls.hidden = false;
      calls.replaceChildren();
      editor.replaceChildren();
      choices.replaceChildren();
      showReadProblem(calls, "Calls could not be loaded.");
    }
  }

  // Fixed heights in rem keep the scroll extent independent of how many
  // buttons are mounted. Keep the focused button alive when scrolling.
  const rowHeight = 70 / 16, dayHeight = 50 / 16;
  let displayed = [], items = [], list = null, listHeight = 0, drawn = null;
  function paintCalls() {
    if (!calls || !history || drawn === history) return;
    if (window.RichRedraw.defer(choices, paintCalls)) return;
    drawn = history;
    const scroll = sheetCall ? listScroll : list?.scrollTop || 0;
    const rows = visibleRows();
    displayed = rows.filter(c => !c.live && !c.onCalendar);
    calls.hidden = false;
    const destination = editor.querySelector(".cc-question select")?.value;
    if ((!history.companies?.length && editor.querySelector(".cc-question")) ||
        (destination && !history.companies?.some(c => c.id === destination))) editor.replaceChildren();
    const extras = document.createElement("div");
    $("cc-calls-h").firstChild.textContent = earlier ? "Earlier calls" : "Your calls";
    $("cc-calls-h").querySelector("span").textContent = String(rows.length);
    drawSearch(extras, rows);
    if (history.unavailable) showReadProblem(extras, "Some calls could not be read.");
    if (history.gapStatusUnavailable) showReadProblem(extras, "Could not read the status of unrecorded calls.");
    earlierOptions(extras, rows.length);
    // Keep identical search actions mounted too. Rebuild changed groups
    // together, since invitation buttons close over a specific person.
    const prior = [...calls.children].filter(child => child !== list);
    const next = [...extras.children];
    if (prior.length !== next.length || next.some((child, i) => !prior[i].isEqualNode(child))) {
      for (const child of prior) child.remove();
      for (const child of next) calls.insertBefore(child, list);
    }
    if (askSaved) {
      askSaved = false;
      calls.querySelector(".cc-ask")?.click();
    }
    if (!rows.length) {
      list?.remove();
      list = null;
      return;
    }
    items = [];
    listHeight = 0;
    let day = "";
    let index = 0;
    rows.forEach(c => {
      const label = dayFormat.format(c.startsAt);
      if (!term.trim() && day !== label) {
        day = label;
        items.push({ top: listHeight, day, date: c.startsAt });
        listHeight += dayHeight;
      }
      items.push({ top: listHeight, c, index: c.onCalendar || c.live ? null : index++, day: label });
      listHeight += rowHeight;
    });
    if (!list) {
      list = document.createElement("div");
      list.className = "cc-scroll";
      list.style.setProperty("--cc-row", rowHeight + "rem");
      list.style.setProperty("--cc-day", dayHeight + "rem");
      list.setAttribute("aria-labelledby", "cc-calls-h");
      list.append(document.createElement("div"));
      calls.append(list);
      list.addEventListener("scroll", drawRows, { passive: true });
      list.addEventListener("keydown", navigateRows);
    }
    list.firstChild.style.height = listHeight + "rem";
    list.scrollTop = scroll;
    drawRows();
  }

  function itemKey({c, day}) {
    if (!c) return day;
    if (c.live || c.onCalendar) return JSON.stringify([c.companyId, c.startsAt, c.title, !!c.live]);
    return resultKey(c);
  }

  function drawRows() {
    if (!list || !list.clientHeight || window.RichRedraw.defer(list, drawRows)) return;
    const scale = parseFloat(getComputedStyle(document.documentElement).fontSize);
    const from = list.scrollTop / scale - 18, to = (list.scrollTop + list.clientHeight) / scale + 18;
    const space = list.firstChild;
    // Reuse the existing window on scroll. A new history has new item
    // objects, so its rows are patched by identity, even after a reorder.
    const nodes = [];
    const mounted = new Map(Array.from(space.children, node => [node.dataset.itemKey, node]));
    let lo = 0, hi = items.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (items[mid].top + rowHeight < from) lo = mid + 1;
      else hi = mid;
    }
    const indices = [];
    for (let i = lo; i < items.length && items[i].top < to; i++) indices.push(i);
    if (space.contains(document.activeElement)) {
      const active = document.activeElement.dataset.itemKey;
      const position = Number(document.activeElement.dataset.item);
      const index = items[position] && itemKey(items[position]) === active
        ? position : items.findIndex(item => itemKey(item) === active);
      if (index >= 0 && !indices.includes(index)) {
        if (index < lo) indices.unshift(index);
        else indices.push(index);
      }
    }
    for (const i of indices) {
      const { top, c, day, date, index } = items[i];
      const key = itemKey(items[i]);
      const old = mounted.get(key);
      if (old && old.ccItem === items[i]) {
        nodes.push(old);
        continue;
      }
      const node = document.createElement(!c ? "h3" : index === null ? "div" : "button");
      node.dataset.itemKey = key;
      node.className = c ? "cc-call" : "cc-day";
      node.style.top = top + "rem";
      node.dataset.item = i;
      if (!c) {
        const now = new Date(), yesterday = new Date(now);
        yesterday.setDate(now.getDate() - 1);
        node.textContent = new Date(date).getFullYear() === now.getFullYear() ? localDay.format(date) : day;
        const tag = day === dayFormat.format(now) ? "Today" : day === dayFormat.format(yesterday) ? "Yesterday" : "";
        if (tag) {
          const badge = document.createElement("b");
          badge.textContent = tag;
          node.append(badge);
          if (tag === "Today" && !filter && !earlier) {
            const count = history.agenda?.filter(c => c.onCalendar).length;
            if (count) {
              const summary = document.createElement("span");
              summary.textContent = count + " on your calendar";
              node.append(summary);
            }
          }
        }
      } else {
        if (index !== null) {
          node.type = "button";
          node.dataset.ccRow = c.id;
          node.dataset.index = index;
        }
        const record = c.filed && call(c.id);
        const company = c.gap ? "" : record?.question ? "Which company?" : homeLabel(c);
        const invited = !c.onCalendar && c.invited ? c.invited + " (invited)" : "";
        const sub = c.gap ? c.detail || "" : c.onCalendar ? (c.invited ? c.invited + " (invited)" : "") :
          c.live ? "Take Notes was pressed at " + timeFormat.format(c.startsAt) + "." :
          c.breaks?.length ? "Saved audio through " + timeFormat.format(c.breaks.at(-1)[0]) +
            (c.breaks.at(-1)[1] ? ". Recording resumed at " + timeFormat.format(c.breaks.at(-1)[1]) + "." : ". Nothing after that.") :
          c.writing && !c.interrupted ? "Recording saved." :
          c.counts && !c.missing && !c.interrupted ? "Decisions " + c.counts[0] + " · Your actions " + c.counts[1] :
          results?.get(resultKey(c))?.detail || (c.scheduled ? "Scheduled " + timeFormat.format(c.scheduled) : record?.reason || "");
        const [marker, state] = rowState(c);
        node.title = [day, c.gap === "private" ? rowTime(c) : timeRange(c), c.title, invited, sub, company, state].filter(Boolean).join(" · ");
        node.setAttribute("aria-label", node.title);
        const prefix = (term.trim() ? "<b>" + esc(shortDay.format(c.startsAt)) + "</b> · " : "") + (c.live ? "from " : "");
        node.innerHTML = '<span class="cc-call-t">' + prefix + esc(rowTime(c)) +
          '</span><span class="cc-call-m"><span class="cc-call-h"><b>' + esc(c.title) + '</b>' +
          (invited ? '<span>' + esc(invited) + '</span>' : '') + '</span><span class="cc-call-s">' + esc(sub) +
          '</span></span><span class="cc-call-co">' + (c.gap ? "" : c.personal ? I.none : I.co) + '<span>' + esc(company) +
          '</span></span><span class="cc-call-st is-' + marker + '" data-company="' + esc(company) +
          '"><i aria-hidden="true"></i><span>' + esc(state) + '</span></span>';
        if (c.gap) node.classList.add("is-" + c.gap);
        if (record?.question) node.classList.add("is-held");
      }
      nodes.push(node);
    }
    window.RichRedraw.rows(space, nodes, node => node.dataset.itemKey, drawRows);
    for (const node of space.children) node.ccItem = items[Number(node.dataset.item)];
  }

  function navigateRows(e) {
    const button = e.target.closest("[data-index]");
    if (!button) return;
    const i = Number(button.dataset.index), last = displayed.length - 1;
    const target = { ArrowUp: i - 1, ArrowDown: i + 1, Home: 0, End: last }[e.key];
    if (!Number.isInteger(target) || target < 0 || target > last) return;
    e.preventDefault();
    const item = items.find(entry => entry.index === target);
    const scale = parseFloat(getComputedStyle(document.documentElement).fontSize);
    if (item.top * scale < list.scrollTop || (item.top + rowHeight) * scale > list.scrollTop + list.clientHeight) {
      list.scrollTop = (item.top - dayHeight) * scale;
      drawRows();
    }
    list.querySelector('[data-index="' + target + '"]')?.focus({ preventScroll: true });
  }

  let playback = null;
  function stopPlayback() {
    if (!playback) return;
    const { player, id, button } = playback;
    playback = null;
    if (player) {
      player.pause();
      player.removeAttribute("src");
      player.load();
    }
    if (id) bridge.invoke("call_history_close", { id }).catch(() => {});
    button.textContent = button.dataset.play;
    button.setAttribute("aria-label", "Play from " + button.dataset.play);
  }

  async function playPassage(button, args, status) {
    const stopping = playback?.button === button;
    stopPlayback();
    if (stopping) { status.textContent = ""; return; }
    const active = playback = { button };
    const current = () => playback === active && button.isConnected && !page.hidden;
    button.textContent = "Stop";
    button.setAttribute("aria-label", "Stop playback");
    status.textContent = "Opening recording…";
    try {
      const clip = await bridge.invoke("call_history_play", args);
      active.id = clip.id;
      if (!current()) {
        bridge.invoke("call_history_close", { id: clip.id }).catch(() => {});
        return;
      }
      const preview = await bridge.invoke("output_preview", { outputId: clip.id });
      if (!current()) return;
      if (!preview?.url || preview.view !== "audio") throw Error("Recording unavailable.");
      const player = active.player = new Audio();
      const started = performance.now();
      let reported = false;
      const report = outcome => {
        if (reported) return;
        reported = true;
        bridge.invoke("media_moment_playback", { outcome, elapsedMs: Math.round(performance.now() - started) }).catch(() => {});
      };
      const finish = (message, outcome) => {
        if (!current()) return;
        if (outcome) report(outcome);
        stopPlayback();
        status.textContent = message;
      };
      player.onloadedmetadata = () => {
        if (!current()) return;
        if (!Number.isFinite(player.duration) || clip.startMs >= player.duration * 1000) {
          finish("This passage is outside the available recording.", "outsideRecording");
          return;
        }
        player.currentTime = clip.startMs / 1000;
        player.play().catch(() => finish("Playback could not start.", "couldNotPlay"));
      };
      player.onplaying = () => {
        if (!current()) return;
        report("seeked");
        status.textContent = clip.approximate ? "Approximate playback, up to 30 seconds." : "Playing the passage.";
      };
      player.ontimeupdate = () => { if (player.currentTime * 1000 >= clip.endMs) finish(""); };
      player.onended = () => finish("");
      player.onerror = () => finish("Playback unavailable.", "couldNotPlay");
      player.src = preview.url;
    } catch (error) {
      if (!current()) return;
      stopPlayback();
      status.textContent = String(error.message || error);
    }
  }

  function transcriptFor(row, box) {
    const args = { call: row.id, company: row.companyId };
    const toggle = document.createElement("button"), content = document.createElement("div");
    toggle.type = "button";
    toggle.className = "desk-btn cc-transcript";
    content.className = "cc-passages";
    content.id = "cc-transcript-content";
    toggle.setAttribute("aria-controls", content.id);
    const heading = document.createElement("h3");
    const automatic = row.ready && row.missing === 0;
    heading.textContent = "Transcript";
    if (automatic) heading.tabIndex = -1;
    else heading.append(toggle);
    box.append(heading, content);
    const expand = open => {
      content.hidden = !open;
      toggle.textContent = open ? "Hide transcript" : "View transcript";
      toggle.setAttribute("aria-expanded", String(open));
      if (!open) stopPlayback();
    };
    expand(false);
    const status = document.createElement("p");
    status.setAttribute("role", "status");
    const lines = new Map();
    const address = ({ session, line, stamp }) => JSON.stringify([session, line, stamp]);
    function draw(parts) {
      content.replaceChildren(status);
      lines.clear();
      const caption = document.createElement("p");
      caption.textContent = "The recording as it was heard. It is never edited. A channel alone cannot identify a speaker.";
      content.append(caption);
      for (const [index, part] of parts.entries()) {
        const title = document.createElement("h3");
        title.textContent = (parts.length > 1 ? "Recording " + (index + 1) + " · " : "") +
          (part.date || dayFormat.format(part.startsAt)) + " · " + timeFormat.format(part.startsAt);
        if (parts.length > 1) content.append(title);
        if (!part.lines.length || !part.available) {
          const problem = document.createElement("p");
          problem.textContent = part.lines.length ? "Recording unavailable. The transcript is below." : "Transcript unavailable.";
          content.append(problem);
        }
        for (const { stamp, line, speaker, words } of part.lines) {
          const p = document.createElement("p");
          if (stamp) {
            const source = { session: part.session, line, stamp };
            lines.set(address(source), p);
            p.tabIndex = -1;
            p.className = "cc-words";
            const time = document.createElement(part.available ? "button" : "strong");
            time.textContent = stamp;
            if (part.available) {
              time.type = "button";
              time.className = "cc-play";
              time.dataset.play = stamp;
              time.setAttribute("aria-label", "Play from " + stamp);
              time.onclick = () => playPassage(time, { ...args, ...source }, status);
            }
            const channel = document.createElement("span");
            channel.textContent = speaker === "Microphone · speaker not identified" ? "Your microphone" : speaker || "Speaker not identified";
            const spoken = document.createElement("span");
            spoken.textContent = words;
            p.append(time, channel, spoken);
          } else p.append(words);
          content.append(p);
        }
      }
    }
    let loaded = false, loading;
    async function open(source) {
      expand(true);
      if (!loaded) {
        try {
          content.replaceChildren(status);
          status.textContent = "Loading transcript…";
          loading ||= bridge.invoke("call_history_transcript", args);
          const parts = await loading;
          if (!box.isConnected || page.hidden || content.hidden) return;
          if (!loaded) draw(parts);
          loaded = true;
        } catch (_) {
          loading = null;
          status.textContent = "Transcript could not be opened. ";
          const retry = document.createElement("button");
          retry.className = "desk-btn cc-read-again";
          retry.type = "button";
          retry.textContent = "Try again";
          retry.onclick = () => open(source);
          status.append(retry);
          return;
        }
      }
      status.textContent = "";
      if (source) {
        const target = lines.get(address(source));
        if (!target) status.textContent = "That passage is unavailable. The transcript is below.";
        const anchor = target || (automatic ? heading : toggle);
        anchor.focus({ preventScroll: true });
        anchor.scrollIntoView({ block: "center" });
      }
    }
    box.openPassage = open;
    toggle.onclick = () => content.hidden ? open(null) : expand(false);
    // Read long transcripts only when the reader reaches the transcript
    // or follows a source. Partial records keep the explicit toggle.
    if (automatic) {
      const nearby = new IntersectionObserver(entries => {
        if (!entries.some(e => e.isIntersecting)) return;
        nearby.disconnect();
        if (box.isConnected && !page.hidden && !loaded && !loading) open(null);
      }, {root:page});
      nearby.observe(box);
      box.disconnect = () => nearby.disconnect();
    }
    return source => {
      const link = document.createElement("button");
      link.type = "button";
      link.className = "cc-source";
      link.textContent = "Source " + source.stamp;
      link.onclick = () => open(source);
      return link;
    };
  }

  async function readNotes(c, body, actions, meetingSource) {
    const request = ++detailRequest;
    body.textContent = "Loading notes…";
    try {
      const notes = await bridge.invoke("call_history_notes", { call: c.id, company: c.companyId });
      if (request !== detailRequest || !body.isConnected) return;
      if (notes) {
        body.replaceChildren();
        window.RichTimeline.renderMarkdownInto(body, notes, { meetingSource }, {});
        window.RichCallActions?.notes?.(actions, c, notes, {meetingSource});
      } else if (c.writing) {
        body.innerHTML = '<div class="cc-box"><p><b>Recording saved.</b> The notes are being written and will appear here. Nothing else needs you.</p></div>';
      } else if (c.failed) body.replaceChildren();
      else body.textContent = statusOf(c);
    } catch (_) {
      if (request !== detailRequest || !body.isConnected) return;
      body.replaceChildren();
      showReadProblem(body, "These notes could not be opened.", true);
    }
  }

  function gapDetails(row) {
    const box = document.createElement("div");
    box.className = "cc-box";
    if (row.gap === "private") {
      box.innerHTML = "<p><b>No notes, your choice.</b> Nothing was recorded. No title, names or invitation were kept with this call.</p><p>Rich never raises this call or asks about it.</p>";
    } else if (row.gap === "unknown") {
      box.innerHTML = "<p><b>No notes. Reason not known.</b> Rich treats this as a call you may have skipped on purpose and never raises it.</p><p>A calendar entry alone does not show that the call happened or that you were on it.</p>";
    } else if (row.gap === "failed") {
      box.classList.add("is-bad");
      box.innerHTML = "<p><b>Recording failed.</b> No saved audio could be verified.</p>";
    } else {
      box.innerHTML = "<p><b>Not recorded. The prompt was not answered.</b> " + esc(row.title) + " from " + esc(timeRange(row)) + ".</p><p>" +
        (row.calendarTitle ? "On your calendar then: " + esc(row.calendarTitle) + ". The title is read from your calendar when you look here. It is not copied into the record." : "No matching calendar entry available.") +
        '</p><p><button type="button" class="desk-btn">That was on purpose</button> turns this into a private line and removes the title.</p>';
      const button = box.querySelector("button");
      button.onclick = async () => {
        button.disabled = true;
        try {
          await bridge.invoke("meeting_gap_private", {start:row.startsAt});
          if (selected === row) await loadHistory();
        } catch {
          button.disabled = false;
          if (box.querySelector('[role="alert"]')) return;
          const error = document.createElement("p");
          error.setAttribute("role", "alert");
          error.textContent = "Could not mark this call private. Try again.";
          box.append(error);
        }
      };
    }
    return box;
  }

  function paintSheet() {
    if (window.RichRedraw.defer(sheet, paintSheet)) return;
    if (!sheet || !sheetCall) return;
    const c = call(sheetCall);
    // Preserve the existing path when a held call was just answered.
    if (c?.state === "filed" && c.thread && !page.hidden && (!selected || (selected.filed && !selected.companyId))) {
      closeSheet();
      window.RichBriefOpenThread(c.thread).catch(() => {});
      return;
    }
    if (!selected && !c) { closeSheet(); return; }
    const row = selected || history?.rows.find(r => r.id === c.id && r.companyId === (c.company?.id || null));
    const key = JSON.stringify([row, c && shows(c, null), !row && (!!history || historyFailed)]);
    if (sheet.dataset.ccShows === key && !sheet.hidden) return;
    stopPlayback();
    sheet.querySelector(".cc-record")?.disconnect?.();
    const card = sheet.querySelector(":scope > .question-row");
    const focus = document.activeElement;
    const keepHeading = focus === sheet.querySelector("h2");
    const sameQuestion = c?.question && sheet.dataset.ccQuestion === JSON.stringify(c.question);
    const keepCard = card?.contains(focus) && sameQuestion && c.state === "held" && view.multi;
    sheet.dataset.ccQuestion = JSON.stringify(c?.question || null);
    sheet.dataset.ccShows = key;
    page.classList.add("cc-on-sheet");
    sheet.hidden = false;
    // Keep the question itself mounted during a late history read. The
    // pressed option or partially entered answer belongs to this card.
    const saved = keepCard && card.parentElement === sheet ? card : null;
    for (const child of [...sheet.children]) if (child !== saved) child.remove();
    const back = document.createElement("div");
    back.className = "cc-backbar";
    const label = returnFromPalette ? returnLabel : earlier ? "Earlier calls" : "Your calls";
    back.innerHTML = '<button type="button" class="cc-back" data-cc-back>' + I.back + esc(label) + "</button>";
    sheet.insertBefore(back, saved);
    const h = document.createElement("h2");
    h.textContent = row?.title || c?.title || "Call";
    $("page-crumb").textContent = "RichBrief · " + h.textContent;
    h.tabIndex = -1;
    sheet.insertBefore(h, saved);
    if (keepHeading) h.focus({preventScroll:true});
    const meta = document.createElement("p");
    meta.className = "cc-sheet-meta";
    if (row) {
      const [marker, state] = rowState(row);
      meta.innerHTML = esc(dayFormat.format(row.startsAt)) + " · " + esc(rowTime(row)) +
        ' · <span class="cc-call-st is-' + marker + '"><i aria-hidden="true"></i>' + esc(state) +
        '</span>' + (row.gap ? "" : ' · <span class="cc-call-co">' + (row.personal ? I.none : I.co) + esc(homeLabel(row)) + "</span>");
    } else meta.textContent = when(c.startsAt);
    sheet.insertBefore(meta, saved);
    if (row?.gap) {
      sheet.append(gapDetails(row));
      return;
    }
    let failure;
    for (const [end, resumed] of row?.breaks || []) {
      const box = document.createElement("div");
      box.className = "cc-box is-bad";
      const precise = ms => new Date(ms).toLocaleTimeString("en-US", {hour:"numeric", minute:"2-digit",second:"2-digit"});
      const stop = esc(precise(end));
      if (!resumed && row.recordings === 1 && end > row.startsAt) {
        const minutes = (end - row.startsAt) / 60000;
        const duration = Number.isInteger(minutes) ? ", " + minutes + (minutes === 1 ? " minute" : " minutes") : "";
        const range = esc(precise(row.startsAt)) + " to " + stop + duration;
        const kept = row.missing === 0 ? "audio and transcript" : "audio";
        box.innerHTML = "<p><b>The recording failed at " + stop + ".</b></p><p><b>Saved:</b> " + kept +
          " from " + range + ". <b>Not saved:</b> anything after " + stop + ".</p>";
        if (!row.ready && !row.writing) {
          failure = box;
          const status = document.createElement("p");
          status.setAttribute("role", "status");
          status.textContent = row.missing ? "No transcript or notes are available." : "No notes are available.";
          box.append(status);
        }
      } else box.innerHTML = resumed ?
        "<p><b>Partial.</b> The recording stopped at " + stop + " and started again at " + esc(precise(resumed)) +
        ". That time is missing from the recording.</p>" :
        "<p><b>The recording failed at " + stop + ".</b></p><p><b>Saved:</b> audio through " + stop + ". Nothing after that.</p>";
      sheet.append(box);
    }
    if (row?.invited && !failure) {
      const people = document.createElement("p");
      people.className = "cc-sheet-meta";
      people.textContent = row.invited + " (invited). The invitation does not establish who spoke.";
      sheet.insertBefore(people, saved);
    }
    if (c && view.multi && (!row || (row.filed && row.companyId === (c.company?.id || null)))) {
      sheet.insertBefore(filedLine(c, false), saved);
      if (!saved && c.question && window.RichQuestions) {
        sheet.append(window.RichQuestions.render(c.question, { showIdentity: () => false, showAvatar: () => false }));
      }
    }
    const body = document.createElement("div");
    body.className = "tl-prose";
    sheet.append(body);
    if (row) {
      const actions = document.createElement("div");
      actions.className = "cc-actions";
      const heading = document.createElement("h3");
      heading.className = "cc-notes-heading";
      heading.textContent = "Notes";
      if (!failure) {
        body.before(heading, actions);
        window.RichCallActions?.mount?.(actions, row);
      }
      if (row.failed) {
        const line = failure || document.createElement("div");
        if (!failure) {
          line.className = "cc-box is-bad";
          line.innerHTML = '<p role="status">The notes could not be finished.</p>';
          actions.after(line);
        }
        const status = line.querySelector('[role="status"]');
        const retry = document.createElement("button");
        retry.type = "button";
        retry.className = "desk-btn desk-btn--primary";
        retry.dataset.ccRetry = "";
        retry.textContent = "Try again";
        line.append(retry);
        retry.onclick = async () => {
          if (retry.disabled) return;
          retry.disabled = true;
          try {
            await bridge.invoke("meeting_retry_call",{call:row.id,company:row.companyId || null});
            if (line.isConnected) {
              status.textContent = "Writing your notes…";
              retry.remove();
            }
          } catch {
            status.textContent = "Could not restart these notes. Check that the recording or transcript is still available.";
            retry.disabled = false;
          }
        };
      }
      if (failure && row.missing) return;
      const transcript = document.createElement("div");
      transcript.className = "cc-record";
      sheet.append(transcript);
      const source = transcriptFor(row, transcript);
      if (!failure) readNotes(row, body, actions, source);
    }
    else if (history || historyFailed) showReadProblem(body, "These notes could not be opened.", true);
    else body.textContent = "Loading notes…";
  }

  let listScroll = 0, pageScroll = 0;
  function openSheet(id, row = null, passage = null) {
    if (!settings.hidden) showSettings(false);
    listScroll = list?.scrollTop || 0;
    pageScroll = page.scrollTop;
    sheetCall = id;
    selected = row;
    window.RichNavRail?.showPage?.("brief");
    paintSheet();
    page.scrollTop = 0;
    sheet?.querySelector("h2")?.focus({ preventScroll: true });
    if (passage && selected === row) sheet?.querySelector(".cc-record")?.openPassage?.(passage);
  }
  function closeSheet() {
    stopPlayback();
    const prior = selected;
    selected = null;
    sheetCall = null;
    detailRequest++;
    if (!sheet || sheet.hidden) return;
    sheet.hidden = true;
    sheet.querySelector(".cc-record")?.disconnect?.();
    sheet.dataset.ccShows = "";
    sheet.replaceChildren();
    page.classList.remove("cc-on-sheet");
    if (!page.hidden) $("page-crumb").textContent = "RichBrief";
    if (list) list.scrollTop = listScroll;
    drawRows();
    page.scrollTop = pageScroll;
    const back = returnFromPalette;
    returnFromPalette = null;
    if (back && !page.hidden) return back();
    if (prior && list && !page.hidden) {
      const index = displayed.findIndex(r => r.id === prior.id && r.companyId === prior.companyId);
      list.querySelector('[data-index="' + index + '"]')?.focus({ preventScroll: true });
    }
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
  function railRow(key, title, sub, onClick, active) {
    const li = document.createElement("li");
    li.className = "nav-thread-item cc-needs-row";
    li.dataset.callKey = key;
    li.innerHTML = '<div class="nav-thread-row chat-list-row' + (active ? " is-active" : "") + '"><button type="button" class="nav-thread chat-list-row-button" title="' + esc(title) + '"' +
      (active ? ' aria-current="true"' : "") + '><span class="nav-thread-title">' + esc(title) + '</span><span class="chat-list-sub cc-rail-sub">' + esc(sub) + "</span></button></div>";
    li.querySelector("button").addEventListener("click", onClick);
    return li;
  }
  let missedCount = 0;
  function counts(state) {
    const n = state?.recording || state?.paused || state?.helpLevel === "on-demand" ? 0 : state?.unansweredCount || 0;
    if (missedCount === n) return;
    missedCount = n;
    railChanged();
  }

  // A single neutral route in Needs you. Only an explicit click reads the
  // passages. Leave the editor, draft and current company alone on arrival.
  let noticeKey = "", noticeRequest = 0, lastSearch = null, notice = null;
  const checkNotice = async () => {
    const ticket = ++noticeRequest;
    const active = await bridge.invoke("meeting_notice",{}).catch(() => null);
    if (ticket !== noticeRequest) return;
    const key = typeof active?.key === "string" ? active.key : "";
    if (key === noticeKey) return;
    noticeKey = key;
    if (notice?.key !== key) closeNotice();
    railChanged();
  };
  function closeNotice() {
    if (!notice) return;
    notice = null;
    page.querySelector(".cc-brief")?.remove();
    page.classList.remove("cc-reading-notice");
    if (!page.hidden) $("cc-query")?.focus({preventScroll:true});
  }
  async function openNotice(key) {
    const result = await bridge.invoke("meeting_notice",{key}).catch(() => null);
    if (!key || key !== noticeKey || key !== result?.key) return checkNotice();
    const daily = result.briefing;
    if (daily ? !Array.isArray(daily) || !daily.length || daily.length > 3 : result.points?.length !== 2) return checkNotice();
    if (page.hidden) {
      if (lastSearch) {
        filter = lastSearch.filter;
        term = lastSearch.term;
      }
      window.RichNavRail.showPage("brief");
    }
    if (!settings.hidden) showSettings(false);
    if (sheetCall) {returnFromPalette = null; closeSheet();}
    closeNotice();
    notice = result;
    const card = document.createElement("section");
    card.className = "cc-brief";
    card.setAttribute("aria-label","From Rich today");
    card.innerHTML = '<button class="cc-back" type="button">Back to your calls</button><h2 tabindex="-1">From Rich today</h2>';
    card.querySelector("button").onclick = closeNotice;
    const done = document.createElement("button");
    done.className = "desk-btn";
    done.textContent = "Got it";
    done.type = "button";
    done.onclick = async () => {
      done.disabled = true;
      const value = await bridge.invoke("meeting_notice",{key,dismiss:true}).catch(() => null);
      if (value?.dismissed) {closeNotice(); checkNotice();}
      else done.disabled = false;
    };
    const entries = daily || [result];
    for (const entry of entries) {
      const item = document.createElement("div");
      item.className = "cc-brief-i";
      const text = document.createElement("p");
      const heading = document.createElement("b");
      heading.textContent = daily ? [entry.company,timeFormat.format(entry.at),entry.title].join(" · ") + ". " : "Two calls disagree. ";
      text.append(heading);
      const links = document.createElement("p");
      links.className = "cc-brief-s";
      if (daily) text.append(entry.line);
      for (const point of entry.points) {
        const date = localDay.format(point.at);
        if (!daily) text.append(date + " · “" + point.words + "” ");
        const source = document.createElement("button");
        source.type = "button";
        source.className = "cc-brief-src";
        const when = document.createElement("b");
        when.textContent = date;
        source.append(when," · " + point.title + (daily ? "" : " · " + point.passage.stamp) + " ›");
        source.onclick = () => {
          if (notice?.key !== key) return;
          openSearchHit(point,() => card.querySelector("h2")?.focus(),"From Rich today");
        };
        links.append(source);
      }
      if (!daily) text.append("I have not checked any document for the old decision.");
      if (entry === entries.at(-1)) links.append(done);
      item.append(text,links);
      card.append(item);
    }
    page.classList.add("cc-reading-notice");
    page.append(card);
    card.querySelector("h2").focus();
  }
  function needsRows() {
    const rows = view.multi ? view.calls.filter((c) => c.state === "held" && c.question)
      .map((c) => railRow("held:" + c.id, c.title, "RichBrief · Which company?", () => openSheet(c.id), sheetCall === c.id && !page?.hidden)) : [];
    const key = noticeKey;
    if (key) rows.unshift(railRow("notice:" + key, "RichBrief", "From Rich today", () => openNotice(key), !!notice));
    else if (missedCount) rows.unshift(railRow("missed", "RichBrief", missedCount + (missedCount === 1 ?
      " call today has no notes." : " calls today have no notes."), () => bridge.invoke("meeting_show_count").catch(()=>{}),false));
    return rows;
  }
  function linkRows(entity) {
    if (!view.multi) return [];
    return view.calls.filter((c) => c.state === "filed" && c.link && c.link.id === entity)
      .map((c) => railRow("link:" + c.id, c.title, "In " + c.company.name, () => showPointer(c.id), pointerCall === c.id));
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
    if (!page?.hidden && history) drawn = null;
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
    bridge.listen("meeting-capture-starting", () => {stopPlayback(); closeNotice();});
    bridge.listen("meeting-notice-changed", checkNotice);
    checkNotice();
    bridge.listen("call-notes-changed", event => {
      const changed = event?.payload ?? event;
      if (changed?.source !== "callPage") return;
      window.RichSearch?.refreshCalls?.(changed.call);
      // The active page refreshes this itself after the write returns.
      if (!page.hidden && sheetCall !== changed.call) loadHistory();
    });
    bridge.listen("call-filing", function filingChanged(event) {
      const changed = event?.payload ?? event;
      window.RichSearch?.refreshCalls?.();
      if (!page?.hidden) {
        // Still refresh the list and any search. A different call being
        // filed must not interrupt a passage or a question on this one.
        if (sheetCall && (!changed || typeof changed !== "string" || changed === sheetCall)) {
          // Meeting state also paints this page. Its refresh cannot
          // replace the invalidation of this call's notes.
          if (window.RichRedraw.defer(page, () => filingChanged(event), filingChanged)) return;
          detailRequest++;
          sheet.dataset.ccShows = "";
          stopPlayback();
          sheet.querySelector(".cc-record")?.disconnect?.();
          sheet.querySelector(".cc-record")?.remove();
          sheet.querySelector(".cc-actions")?.remove();
          sheet.querySelector(".tl-prose")?.replaceChildren();
        }
        loadHistory();
      }
      refresh();
    });
    let captureState;
    bridge.listen("meeting-state", event => {
      const s = event?.payload || event;
      counts(s);
      if (s?.recording || s?.audioBusy) stopPlayback();
      const key = JSON.stringify([s?.recording, s?.startedAt, s?.processing]);
      if (key !== captureState && !page?.hidden) loadHistory();
      captureState = key;
    });
    bridge.listen("meeting-agenda-changed", () => { if (!page?.hidden) loadHistory(); });
    bridge.listen("saved-call", event => openSearchHit(event.payload ?? event, null));
    bridge.listen("ask-saved-calls", event => {
      const company = event?.payload ?? event;
      if (editor?.querySelector(".cc-question")) return $("cc-question-text")?.focus();
      leaveHistory();
      filter = typeof company === "string" ? company : "";
      askSaved = true;
      if (page.hidden) window.RichNavRail.showPage("brief");
      else loadHistory();
    });
    bridge.listen("earlier-calls", event => openEarlier("", [], event.payload ?? event));
    bridge.listen("recording-passage", event => openSearchHit(event.payload ?? event, null));
    bridge.listen("call-filing-open", (event) => {
      const id = event && event.payload !== undefined ? event.payload : event;
      refresh().then(() => openWhereItLives(id));
    });
    bridge.listen("rich://chat-list-changed", () => refresh());
  }
  refresh();

  function leaveHistory() {
    if ((!page?.hidden || history) && !earlier) lastSearch = {filter,term};
    closeNotice();
    askSaved = false;
    clearTimeout(nextAgenda);
    queryTicket++;
    clearTimeout(queryTimer);
    earlier = promptNumber = earlierReason = null;
    filter = term = "";
    searching = unmatched = searchFailure = false;
    results = paletteHit = returnFromPalette = null;
    returnLabel = "";
    displayed = [];
    listRequest++;
    if (sheetCall) closeSheet();
    // No stale names or notes on re-entry after a change of home.
    history = drawn = list = null;
    items = [];
    calls?.replaceChildren();
    editor?.replaceChildren();
    choices?.replaceChildren();
    if (settings) settings.hidden = true;
    page?.classList.remove("cc-configuring");
  }

  function nextMeeting() {
    return history?.agenda?.find(c => c.onCalendar && c.startsAt > Date.now());
  }

  window.RichCallFiling = { nextMeeting, openEarlier, openSearchHit, openRelated, loadHistory, leaveHistory, filedSlot, needsRows, linkRows, asking, openQuestion, refresh, openWhereItLives };
})();
