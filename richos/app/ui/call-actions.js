"use strict";
// CORRECT, DONE AND UNDO ON A CALL'S PAGE (richos-hq docs/prds/2026-12-14-richbrief-everyday-meetings.md
// section 2; the CEO's chosen design, round 148: each notes line with Correct and, on his own
// actions, Done; "Corrected by you" or "Closed on your word" with Undo on the line).
//
// The call page (call-filing.js) owns the page and the notes; it gives this file a slot before the
// notes, `div.cc-actions`, and calls:
//
//   window.RichCallActions.mount(actions, row)         when the page is drawn for `row`
//   window.RichCallActions.notes(actions, row, notes)  once the notes' Markdown is read and drawn
//
// Every change is the app's one write (`call_notes_change`, the same operation Rich's
// change_call_notes tool uses): nothing reads as saved until Rust answers `saved`. The window
// sends the call's id, its company and the exact text; never a path.
(function () {
  const bridge = window.RichBridge;
  if (!bridge) return;

  const SECTIONS = ["Decisions", "Your actions", "Other commitments", "Open questions"];
  const HEAD = /^\*\*(Decisions|Your actions|Other commitments|Open questions):\*\*\s*(.*)$/;
  const BULLET = /^\s*[-*]\s+(.*)$/;
  const DONE = " (Done ";
  const day = new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric" });

  // What Correct edits: the words before the line's source marks, raw (`meeting-source ...`) or
  // as the page shows them ("Source 02:04"). The app maps the item back to the notes' own text.
  function editable(raw) {
    const at = raw.search(/`(meeting|brief)-source |\s+Source \d{1,2}(:\d{2}){1,2}\b/);
    return (at > 0 ? raw.slice(0, at) : raw).trim();
  }

  // Keep the actual rendered words and source buttons. Only attach controls
  // to a recognized writer section whose lines we can map one for one.
  function groupNotes(prose, notes, row) {
    const groups = [];
    for (const [lineIndex, line] of notes.split("\n").entries()) {
      const head = line.match(HEAD);
      if (head) {
        const text = head[2].trim();
        groups.push({ section: head[1], lines: text ? [{ raw: text, lineIndex }] : [] });
        continue;
      }
      const bullet = line.match(BULLET);
      if (bullet && groups.length) groups.at(-1).lines.push({ raw: bullet[1].trim(), lineIndex });
    }
    const paragraphs = [...prose.children].filter(p => {
      const label = p.firstChild;
      return p.matches(".tl-md-p, p") && label?.nodeName === "STRONG" &&
        SECTIONS.includes(label.textContent.trim().replace(/:$/, ""));
    });
    if (!groups.length) return [];
    const drawn = [];
    const mapped = new Set();
    for (const [i, p] of (paragraphs.length === groups.length ? paragraphs : []).entries()) {
      const { section, lines } = groups[i];
      const label = p.firstChild;
      if (label.textContent.trim() !== section + ":" || !lines.length) continue;
      const list = p.nextElementSibling?.matches("ul") ? p.nextElementSibling : null;
      const inline = p.textContent.slice(label.textContent.length).trim();
      if (p.querySelectorAll("strong").length > 1 && p.textContent.includes("\n")) continue;
      const targets = [...(inline ? [p] : []), ...Array.from(list?.children || [])];
      if (targets.length !== lines.length) continue;
      mapped.add(i);
      const block = el("section", "ca-section");
      const contents = el("ul", "ca-lines");
      block.append(el("h4", null, section), contents);
      p.before(block);
      label.remove();
      for (const [index, target] of targets.entries()) {
        const { raw, lineIndex } = lines[index];
        const line = el("li", "ca-line");
        const words = el("div", "ca-words");
        words.append(...target.childNodes);
        line.append(words);
        contents.append(line);
        if (raw === "None recorded.") line.classList.add("ca-none");
        else drawn.push({ line, item: { section, raw, lineIndex } });
      }
      p.remove();
      list?.remove();
    }
    // Older Markdown can merge two headings into one paragraph or
    // split a bullet over several nodes. Never attach the wrong button to
    // those words. Preserve the original and its links, then show only the
    // unmapped items with their own controls, using the saved line indices.
    for (const [i, {section, lines}] of groups.entries()) {
      if (mapped.has(i)) continue;
      const list = el("ul", "ca-lines");
      for (const item of lines) {
        if (!item.raw || item.raw === "None recorded.") continue;
        const line = el("li", "ca-line");
        line.append(el("div", "ca-words", editable(item.raw)));
        list.append(line);
        drawn.push({line, item:{...item, section}});
      }
      if (!list.childElementCount) continue;
      const block = el("section", "ca-section");
      block.append(el("h4", null, section), list);
      prose.append(block);
    }
    // The heading already gives this title and date. Keep any other
    // introductory text, especially a warning about a partial recording.
    const first = prose.firstElementChild;
    if (first?.matches(".tl-md-p") && first.childNodes.length === 1 && first.firstChild.nodeName === "STRONG" &&
        first.textContent.trim().split(" · ")[0] === row.title && first.nextElementSibling?.matches(".ca-section")) first.remove();
    return drawn;
  }

  const state = new WeakMap(); // actions slot -> { row, notes, changes, editing }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }
  function button(text, cls, onClick) {
    const b = el("button", cls === "ca-link" ? cls : "desk-btn" + (cls ? " " + cls : ""), text);
    b.type = "button";
    b.addEventListener("click", onClick);
    return b;
  }

  function say(actions, text, undo, saved = false) {
    const back = actions.closest(".cc-sheet")?.querySelector(".cc-backbar");
    const host = saved && back ? back : actions;
    const old = back?.querySelector(".ca-said") || actions.querySelector(".ca-said");
    if (old && old.parentElement !== host) old.remove();
    let line = host.querySelector(".ca-said");
    if (!line) { line = el("p", "ca-said"); line.setAttribute("role", "status"); host.append(line); }
    clearTimeout(line.timer);
    line.classList.toggle("is-saved", saved);
    line.textContent = "";
    line.append(el("span", null, text));
    if (undo) line.append(button("Undo", null, undo));
    // Undo stays available beside the item after the confirmation fades.
    if (saved) line.timer = setTimeout(() => line.remove(), 9000);
  }

  async function send(actions, change) {
    const s = state.get(actions);
    if (!s || s.busy) return null;
    s.busy = true;
    actions.classList.add("is-saving");
    try {
      const answer = await bridge.invoke("call_notes_change", { call: s.row.id, company: s.row.companyId || null, change });
      if (answer && answer.status === "saved") return answer;
      say(actions, (answer && answer.say) || "Nothing changed: the notes could not be saved.");
      return null;
    } catch (_) {
      say(actions, "Nothing changed: the notes could not be saved.");
      return null;
    } finally {
      s.busy = false;
      actions.classList.remove("is-saving");
    }
  }

  // Read the notes again exactly as the page reads them, draw them, and put the controls back.
  async function reread(actions) {
    const s = state.get(actions);
    if (!s) return;
    const prose = actions.parentElement && actions.parentElement.querySelector(":scope > .tl-prose");
    try {
      // The host invalidated the prior list. Revalidate this page against
      // the current filing before opening the saved words and their sources.
      await window.RichCallFiling.loadHistory();
      if (!actions.isConnected) return;
      const notes = await bridge.invoke("call_history_notes", { call: s.row.id, company: s.row.companyId || null });
      if (prose && window.RichTimeline && window.RichTimeline.renderMarkdownInto) window.RichTimeline.renderMarkdownInto(prose, notes || "", s.links, {});
      await api.notes(actions, s.row, notes || "", s.links);
      return true;
    } catch (_) {
      say(actions, "Saved. The notes could not be read again; reopen the call to see them.");
    }
  }

  async function changed(actions, answer, line) {
    if (!await reread(actions)) return;
    say(actions, line, answer.undone ? null : async () => {
      const back = await send(actions, { action: "undo", change: answer.change });
      if (back && await reread(actions)) say(actions, reopened(answer), null, true);
    }, true);
  }

  function editLine(actions, target, item) {
    const before = editable(item.raw);
    const holder = el("div", "ca-edit");
    const prior = document.activeElement;
    const input = el("input");
    input.type = "text";
    input.value = before;
    input.setAttribute("aria-label", "Correct this line");
    const save = button("Save", "desk-btn--primary", async () => {
      const after = input.value.trim();
      if (!after || after === before) { cancel(); return; }
      save.disabled = true;
      const answer = await send(actions, { action: "correct", item: item.raw, before, after });
      if (answer) await changed(actions, answer, "Fixed in the notes. The recording is unchanged.");
      else save.disabled = false;
    });
    const was = Array.from(target.childNodes);
    const cancel = () => { target.replaceChildren(...was); prior?.focus(); };
    input.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); save.click(); }
      if (e.key === "Escape") { e.preventDefault(); cancel(); }
    });
    holder.append(input, save, button("Cancel", null, cancel));
    target.replaceChildren(holder);
    input.focus();
    input.select();
  }

  function sentence(text) {
    const value = editable(text);
    return value + (/[.!?]$/.test(value) ? "" : ".");
  }
  function reopened(change) {
    return change.kind === "done" ? "Reopened: " + sentence(change.before) + " It reads open in the record again." : "Put back as it was.";
  }
  // Done belongs only to the user's own dated commitments. Never treat
  // a source timestamp, a bare amount or a date inside the source as due.
  function dated(item) {
    if (item.section !== "Your actions" || item.raw.includes(DONE)) return false;
    const line = editable(item.raw);
    return /\b(?:today|tonight|tomorrow|yesterday|(?:mon|tues|wednes|thurs|fri|satur|sun)day|(?:this|next) (?:week|month|quarter)|(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.? \d{1,2}|\d{1,2} (?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|\d{4}-\d\d-\d\d|\d{1,2}\/\d{1,2})\b/i.test(line);
  }

  function decorate(actions, target, item, changes) {
    target.classList.add("ca-line");
    for (const c of changes) {
      if (c.lineIndex != null && c.lineIndex !== item.lineIndex) continue;
      const line = c.line?.trim().replace(HEAD, "$2").replace(BULLET, "$1").trim();
      if (!c.undoneAt && (line ? line === item.raw : item.raw === c.after)) {
        const date = day.format(new Date(c.at));
        const words = c.kind === "done" ? "Closed on your word, " + date + (c.said ? ": “" + c.said + "”" : ".")
          : "Corrected by you, " + date + ". The recording is unchanged.";
        const tag = el("em", "ca-tagline", words + " ");
        tag.append(button("Undo", "ca-link", async () => {
          const back = await send(actions, { action: "undo", change: c.id });
          if (back && await reread(actions)) say(actions, reopened(c), null, true);
        }));
        if (c.kind === "done") target.classList.add("is-closed");
        target.querySelector(".ca-words").append(tag);
      }
    }
    const acts = el("span", "ca-acts");
    if (dated(item)) {
      acts.append(button("Done", null, async () => {
        const answer = await send(actions, { action: "done", item: item.raw });
        if (answer) await changed(actions, answer, "Closed: " + sentence(answer.before));
      }));
    }
    acts.append(button("Correct", null, () => editLine(actions, target, item)));
    target.append(acts);
  }

  // A meeting answer uses the call page's eligibility and write. Re-read
  // the source before acting so a stale answer cannot close a changed item.
  function promise(card, data, args, current) {
    const action = data.action;
    if (!action || !dated({section:"Your actions",raw:editable(action.item)})) return;
    const closed = action.closed;
    const row = el("span", "rb-state" + (closed ? " is-closed" : ""));
    const stamp = closed && new Date(closed.at).toLocaleString("en-US",{month:"short",day:"numeric",hour:"numeric",minute:"2-digit"});
    if (closed) row.append(el("span","rb-ico","✓"));
    const state = el("span", null, closed ? "Closed on your word, " + stamp + "." :
      "Open in the record. Completion hasn’t been confirmed.");
    state.setAttribute("role","status");
    const act = button(closed ? "Undo" : "Done", closed ? "ca-link" : "rb-done", async () => {
      if (!current() || !card.isConnected || act.disabled) return;
      act.disabled = true;
      try {
        const read = await bridge.invoke("meeting_passage", {...args,play:false});
        if (!current() || !card.isConnected) return;
        if (read.companyId !== data.companyId || read.call !== data.call || read.action?.item !== action.item ||
            read.action?.closed?.change !== closed?.change || read.words !== data.words || read.partial) {
          await card.refresh();
          return;
        }
        const change = closed ? {action:"undo",change:closed.change} : {action:"done",item:action.item};
        const result = await bridge.invoke("call_notes_change", {call:data.call,company:data.companyId,change});
        if (!current() || !card.isConnected) return;
        if (result?.status === "saved") await card.refresh();
        else state.textContent = result?.say || "Nothing changed: the notes could not be saved.";
      } catch (_) {
        if (current()) state.textContent = "Nothing changed: the notes could not be saved.";
      } finally { act.disabled = false; }
    });
    act.setAttribute("aria-label", (closed ? "Undo: " : "Done: ") + editable(action.item));
    row.append(state,act);
    card.append(row);
  }

  const api = {
    promise,
    mount(actions, row) {
      if (!actions || !row) return;
      actions.textContent = "";
      actions.classList.add("ca-slot");
      state.set(actions, { row, notes: "", changes: [], busy: false });
    },
    async notes(actions, row, notes, links) {
      if (!actions || !row) return;
      if (!state.has(actions) || state.get(actions).row.id !== row.id) api.mount(actions, row);
      const s = state.get(actions);
      s.notes = notes || "";
      s.links = links;
      const prose = actions.parentElement?.querySelector(":scope > .tl-prose");
      if (!prose) return;
      const drawn = groupNotes(prose, s.notes, row);
      if (!drawn.length) return;
      let changes = [];
      try {
        const read = await bridge.invoke("call_notes_changes", { call: row.id, company: row.companyId || null });
        if (read && read.status === "read") changes = read.changes || [];
      } catch (_) { /* no history: no Undo lines, every control still works */ }
      s.changes = changes;
      for (const { line, item } of drawn) {
        if (prose.contains(line)) decorate(actions, line, item, changes);
      }
      const closed = prose.querySelectorAll(".ca-line.is-closed").length;
      if (closed) prose.append(el("p", "ca-foot", closed + " closed on your word. Undo is on the line."));
    },
  };
  window.RichCallActions = api;
})();
