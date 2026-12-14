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
    $("bp-cal")?.insertAdjacentElement("afterend", calls);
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
  let historyFailed = false;
  let history = null, listRequest = 0, detailRequest = 0, selected = null;
  const dayFormat = new Intl.DateTimeFormat("en-US", { weekday: "long", month: "long", day: "numeric", year: "numeric" });
  const timeFormat = new Intl.DateTimeFormat("en-US", { hour: "numeric", minute: "2-digit" });
  const timeRange = c => timeFormat.format(c.startsAt) + (c.endsAt > c.startsAt ? " to " + timeFormat.format(c.endsAt) : "");
  const homeLabel = c => c.companyName || (c.personal ? "Not a company call" : "Not filed yet");
  function statusOf(c) {
    if (!c.endsAt) return "Recording started";
    if (c.missing === c.recordings) return c.failed ? "No transcript" : "Transcript unavailable";
    if (c.missing) return "Partial transcript";
    if (c.interrupted) return "Check recording";
    return c.ready ? "Notes ready" : c.failed ? "Notes failed" : "Notes pending";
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
  const visibleRows = () => history.rows.filter(c => matchesFilter(c) &&
    (!earlier || (c.companyId === filter && earlier.has(c.id) && !c.personal)) && (!term.trim() || results?.has(resultKey(c))));

  function changeSearch(next, nextFilter, immediate = false, restoreScroll = 0) {
    const start = performance.now();
    term = next;
    filter = nextFilter;
    clearTimeout(queryTimer);
    const ticket = ++queryTicket;
    searching = !!term.trim();
    results = null;
    unmatched = searchFailure = false;
    if (list) list.scrollTop = 0;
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
        searchFailure = true;
      }
      searching = false;
      drawn = null;
      paintCalls();
      if (list && restoreScroll) { list.scrollTop = restoreScroll; drawRows(); }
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
    const counts = ["Transcripts at the time of your question", full + " available",
      partial + " partial or flagged", missing + " missing", history.unavailable && "List incomplete",
      "Number actually searched unknown"].filter(Boolean).join(" · ");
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

  function askFromHistory(parent) {
    const ask = document.createElement("button");
    ask.type = "button";
    ask.className = "desk-btn cc-ask";
    ask.textContent = "Ask Rich";
    parent.append(ask);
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
        ask.hidden = false;
        ask.focus();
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
    input.placeholder = "Search calls by person, company, word or date";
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
    field.append(input);
    return field;
  }

  function drawSearch(parent, count) {
    // Keep the editor mounted through each keystroke, delayed result and
    // refresh. Replacing even a focused input breaks composition and undo.
    const field = parent.querySelector(".cc-search") || searchField();
    if (!field.parentElement) parent.append(field);
    const input = field.querySelector("input");
    if (input.value !== term) input.value = term;
    const prior = field.querySelector(".cc-clear");
    if (!term) prior?.remove();
    if (term && !prior) {
      const clear = document.createElement("button");
      clear.className = "desk-btn cc-clear";
      clear.type = "button";
      clear.textContent = "Clear search";
      clear.onclick = () => { changeSearch("", filter); input.focus(); };
      input.after(clear);
    }
    const filters = document.createElement("div");
    filters.className = "cc-filters";
    filters.setAttribute("role", "group");
    filters.setAttribute("aria-label", "Filter calls");
    const companies = new Map(history.rows.filter(r => r.companyId).map(r => [r.companyId, r.companyName]));
    const choice = (id, name) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "desk-btn";
      button.textContent = name;
      button.setAttribute("aria-pressed", String(filter === id));
      button.onclick = () => {
        if (calls.querySelector(".cc-asking")) {
          calls.querySelector(".cc-question select")?.focus();
          return;
        }
        earlier = promptNumber = earlierReason = null;
        changeSearch(term, id, true);
        calls.querySelector('.cc-filters [aria-pressed="true"]')?.focus({preventScroll:true});
      };
      filters.append(button);
    };
    choice("", "All calls");
    for (const [id,name] of companies) choice(id, name);
    choice("!gaps", "Without full notes");
    parent.append(filters);
    if (history.companies?.length && !field.querySelector(".cc-ask")) askFromHistory(field);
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
    } else if (!count && history.rows.length && !((promptNumber || earlierReason) && !term.trim())) {
      const empty = document.createElement("p");
      empty.setAttribute("role", "status");
      empty.textContent = unmatched ? "Close the quotation marks in your search." : term.trim() ? "No calls match “" + term.trim() + "”." : "No calls in this view.";
      parent.append(empty);
    }
  }

  let paletteHit = null, returnFromPalette = null;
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
        if (parent.querySelector(".cc-asking")) return $("cc-question-text")?.focus();
        earlier = promptNumber = earlierReason = null;
        changeSearch("", filter, true);
        $("cc-query").focus();
      };
      options.append(find);
    }
    if (promptNumber && history.companies?.length) {
      const question = document.createElement("button");
      question.type = "button";
      question.className = "desk-btn";
      question.textContent = "What might blindside me?";
      question.onclick = () => {
        if (parent.querySelector(".cc-asking")) return $("cc-question-text")?.focus();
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
          parent.querySelector(".cc-ask")?.click();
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
  }

  function openSearchHit(hit, back) {
    paletteHit = hit;
    returnFromPalette = back;
    if (page.hidden) window.RichNavRail.showPage("brief");
    else loadHistory();
  }

  async function loadHistory() {
    if (!calls || page.hidden) return;
    historyFailed = false;
    const request = ++listRequest;
    ++queryTicket;
    clearTimeout(queryTimer);
    const started = performance.now();
    if (!history) {
      calls.hidden = false;
      calls.innerHTML = '<p role="status" id="cc-calls-h">Loading calls…</p>';
    }
    try {
      const prompt = promptNumber;
      const next = await bridge.invoke("call_history_rows", {prompt});
      if (request !== listRequest) return;
      if (!next?.rows) throw Error();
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
          calls.querySelector(".cc-search")?.remove();
          if (selected) closeSheet();
        }
        filter = destination;
        earlierReason = match.reason || null;
        earlier = new Set(filter && !earlierReason ? match.ids : []);
      }
      history = next;
      if (term.trim()) changeSearch(term, filter, true, sheetCall ? listScroll : list?.scrollTop);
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
        const current = history.rows.find(c => c.id === selected.id && c.companyId === selected.companyId);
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
      history = null;
      drawn = null;
      list = null;
      historyFailed = true;
      if (selected) closeSheet();
      else if (sheetCall) paintSheet();
      calls.hidden = false;
      calls.replaceChildren();
      showReadProblem(calls, "Calls could not be loaded.");
    }
  }

  // Fixed heights in rem keep the scroll extent independent of how many
  // buttons are mounted. Keep the focused button alive when scrolling.
  let displayed = [], items = [], list = null, listHeight = 0, drawn = null;
  function paintCalls() {
    if (!calls || !history || drawn === history) return;
    drawn = history;
    const scroll = sheetCall ? listScroll : list?.scrollTop || 0;
    const focus = document.activeElement?.closest?.("[data-cc-row]")?.dataset.ccRow;
    const rows = displayed = visibleRows();
    const chip = document.activeElement?.closest?.(".cc-filters button")?.textContent;
    page.classList.toggle("cc-has-history", history.rows.length > 0);
    calls.hidden = false;
    const editor = calls.querySelector(".cc-search");
    const destination = editor?.querySelector(".cc-question select")?.value;
    if (editor?.querySelector(".cc-ask") && (!history.companies?.length ||
        (destination && !history.companies.some(c => c.id === destination)))) {
      editor.remove();
    }
    for (const child of [...calls.children]) if (child !== editor) child.remove();
    calls.insertAdjacentHTML("afterbegin", '<h2 class="cc-calls-h" id="cc-calls-h">Your calls<span>' + rows.length + '</span></h2>');
    if (earlier) $("cc-calls-h").firstChild.textContent = "Earlier calls";
    drawSearch(calls, rows.length);
    if (chip) {
      Array.from(calls.querySelectorAll(".cc-filters button")).find(b => b.textContent === chip)?.focus({preventScroll:true});
    }
    if (history.unavailable) {
      showReadProblem(calls, "Some calls could not be read.");
    }
    earlierOptions(calls, rows.length);
    if (!rows.length) {
      if (!history.unavailable && !history.rows.length) calls.insertAdjacentHTML("beforeend", '<p class="cc-empty">No recorded calls yet.</p>');
      list = null;
      return;
    }
    items = [];
    listHeight = 0;
    let day = "";
    rows.forEach((c, index) => {
      const label = dayFormat.format(c.startsAt);
      if (day !== label) {
        day = label;
        items.push({ top: listHeight, day });
        listHeight += 2.5;
      }
      items.push({ top: listHeight, c, index, day });
      listHeight += 5;
    });
    list = document.createElement("div");
    list.className = "cc-scroll";
    list.setAttribute("aria-labelledby", "cc-calls-h");
    const space = document.createElement("div");
    space.style.height = listHeight + "rem";
    list.append(space);
    calls.append(list);
    list.addEventListener("scroll", drawRows, { passive: true });
    list.addEventListener("keydown", navigateRows);
    list.scrollTop = scroll;
    drawRows();
    if (focus) Array.from(list.querySelectorAll("[data-cc-row]")).find(b => b.dataset.ccRow === focus)?.focus({ preventScroll: true });
  }

  function drawRows() {
    if (!list || !list.clientHeight) return;
    const scale = parseFloat(getComputedStyle(document.documentElement).fontSize);
    const from = list.scrollTop / scale - 18, to = (list.scrollTop + list.clientHeight) / scale + 18;
    const space = list.firstChild;
    const keep = new Map(Array.from(space.children, n => [Number(n.dataset.item), n]));
    let lo = 0, hi = items.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (items[mid].top + 5 < from) lo = mid + 1;
      else hi = mid;
    }
    let before = null;
    let end = lo;
    while (end < items.length && items[end].top < to) end++;
    for (let i = end - 1; i >= lo; i--) {
      const { top, c, day, index } = items[i];
      let node = keep.get(i);
      keep.delete(i);
      if (!node) {
        node = document.createElement(c ? "button" : "h3");
        node.className = c ? "cc-call" : "cc-day";
        node.style.top = top + "rem";
        node.dataset.item = i;
        if (!c) node.textContent = day;
        else {
          node.type = "button";
          node.dataset.ccRow = c.id;
          node.dataset.index = index;
          const record = c.filed && call(c.id);
          const company = record?.question ? "Which company?" : homeLabel(c);
          const sub = results?.get(resultKey(c))?.detail || (c.invited ? c.invited + " (invited)" : c.scheduled ? "Scheduled " + timeFormat.format(c.scheduled) : record?.reason || "");
          const state = statusOf(c);
          node.title = [day, timeRange(c), c.title, sub, company, state].filter(Boolean).join(" · ");
          node.setAttribute("aria-label", node.title);
          node.innerHTML = '<span class="cc-call-w">' + esc(timeRange(c)) + '</span><span><b>' + esc(c.title) +
            '</b><span>' + esc(sub) + '</span></span><span class="cc-call-co"><b>' + esc(company) + '</b><span>' + esc(state) + '</span></span>';
          if (record?.question) node.classList.add("is-held");
        }
        space.insertBefore(node, before);
      }
      before = node;
    }
    for (const old of keep.values()) if (old !== document.activeElement) old.remove();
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
    if (item.top * scale < list.scrollTop || (item.top + 5) * scale > list.scrollTop + list.clientHeight) {
      list.scrollTop = (item.top - 2.5) * scale;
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
  }

  async function playPassage(button, args, status) {
    const stopping = playback?.button === button;
    stopPlayback();
    if (stopping) { status.textContent = ""; return; }
    const active = playback = { button };
    const current = () => playback === active && button.isConnected && !page.hidden;
    button.textContent = "Stop playback";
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
    box.append(toggle, content);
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
      for (const [index, part] of parts.entries()) {
        const title = document.createElement("h3");
        title.textContent = (parts.length > 1 ? "Recording " + (index + 1) + " · " : "") +
          (part.date || dayFormat.format(part.startsAt)) + " · " + timeFormat.format(part.startsAt);
        content.append(title);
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
            const time = document.createElement(part.available ? "button" : "strong");
            time.textContent = stamp;
            if (part.available) {
              time.type = "button";
              time.className = "desk-btn cc-play";
              time.textContent = time.dataset.play = "Play from " + stamp;
              time.onclick = () => playPassage(time, { ...args, ...source }, status);
            }
            p.append(time, " " + speaker + " · ");
          }
          p.append(words);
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
        const anchor = target || toggle;
        anchor.focus({ preventScroll: true });
        anchor.scrollIntoView({ block: "center" });
      }
    }
    box.openPassage = open;
    toggle.onclick = () => content.hidden ? open(null) : expand(false);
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
        window.RichCallActions?.notes?.(actions, c, notes);
      } else body.textContent = statusOf(c);
    } catch (_) {
      if (request !== detailRequest || !body.isConnected) return;
      body.replaceChildren();
      showReadProblem(body, "These notes could not be opened.", true);
    }
  }

  function paintSheet() {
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
    back.innerHTML = '<button type="button" class="cc-back" data-cc-back>' + I.back + "RichBrief</button>";
    sheet.insertBefore(back.firstChild, saved);
    const h = document.createElement("h2");
    h.textContent = row?.title || c.title;
    h.tabIndex = -1;
    sheet.insertBefore(h, saved);
    if (keepHeading) h.focus({preventScroll:true});
    const meta = document.createElement("p");
    meta.className = "cc-sheet-meta";
    meta.textContent = row ? [dayFormat.format(row.startsAt), timeRange(row), homeLabel(row),
      row.invited ? row.invited + " (invited)" : "", row.interrupted ? "Recording has gaps or warnings" : statusOf(row)].filter(Boolean).join(" · ") : when(c.startsAt);
    sheet.insertBefore(meta, saved);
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
      body.before(actions);
      window.RichCallActions?.mount?.(actions, row);
      const transcript = document.createElement("div");
      transcript.className = "cc-record";
      sheet.append(transcript);
      readNotes(row, body, actions, transcriptFor(row, transcript));
    }
    else if (history || historyFailed) showReadProblem(body, "These notes could not be opened.", true);
    else body.textContent = "Loading notes…";
  }

  let listScroll = 0, pageScroll = 0;
  function openSheet(id, row = null, passage = null) {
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
    sheet.dataset.ccShows = "";
    sheet.replaceChildren();
    page.classList.remove("cc-on-sheet");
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
    bridge.listen("meeting-capture-starting", stopPlayback);
    bridge.listen("call-filing", event => {
      const changed = event?.payload ?? event;
      window.RichSearch?.refreshCalls?.();
      if (!page?.hidden) {
        // Still refresh the list and any search. A different call being
        // filed must not interrupt a passage or a question on this one.
        if (sheetCall && (!changed || typeof changed !== "string" || changed === sheetCall)) {
          detailRequest++;
          sheet.dataset.ccShows = "";
          stopPlayback();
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
      if (s?.recording || s?.audioBusy) stopPlayback();
      const key = JSON.stringify([s?.recording, s?.startedAt, s?.processing]);
      if (key !== captureState && !page?.hidden) loadHistory();
      captureState = key;
    });
    bridge.listen("earlier-calls", event => openEarlier("", [], event.payload ?? event));
    bridge.listen("call-filing-open", (event) => {
      const id = event && event.payload !== undefined ? event.payload : event;
      refresh().then(() => openWhereItLives(id));
    });
    bridge.listen("rich://chat-list-changed", () => refresh());
  }
  refresh();

  function leaveHistory() {
    queryTicket++;
    clearTimeout(queryTimer);
    earlier = promptNumber = earlierReason = null;
    filter = term = "";
    searching = unmatched = searchFailure = false;
    results = paletteHit = returnFromPalette = null;
    displayed = [];
    listRequest++;
    if (sheetCall) closeSheet();
    // No stale names or notes on re-entry after a change of home.
    history = drawn = list = null;
    items = [];
    calls?.replaceChildren();
  }

  window.RichCallFiling = { openEarlier, openSearchHit, openRelated, loadHistory, leaveHistory, filedSlot, needsRows, linkRows, asking, openQuestion, refresh, openWhereItLives };
})();
