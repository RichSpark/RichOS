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

  // The lines a person can correct: each item under the four headings, in the order drawn.
  function itemsOf(notes) {
    const out = [];
    let section = null;
    for (const line of String(notes || "").split("\n")) {
      const head = line.match(HEAD);
      if (head) {
        section = head[1];
        const text = head[2].trim();
        if (text && text !== "None recorded.") out.push({ section, raw: text });
        continue;
      }
      const bullet = section && line.match(BULLET);
      if (bullet) { out.push({ section, raw: bullet[1].trim() }); continue; }
      if (line.trim() && !line.startsWith("**")) section = null;
    }
    return out;
  }

  // What Correct edits: the words before the line's source marks, raw (`meeting-source ...`) or
  // as the page shows them ("Source 02:04"). The app maps the item back to the notes' own text.
  function editable(raw) {
    const at = raw.search(/`(meeting|brief)-source |\s+Source \d{1,2}(:\d{2}){1,2}\b/);
    return (at > 0 ? raw.slice(0, at) : raw).trim();
  }

  // The drawn elements for those lines, in the same order: list items, and a heading's own line.
  function drawnLines(prose) {
    if (!prose) return [];
    return Array.from(prose.querySelectorAll("li, p")).filter((el) => {
      if (el.tagName === "LI") return true;
      const strong = el.firstElementChild;
      if (!strong || strong.tagName !== "STRONG" || !/:\s*$/.test(strong.textContent)) return false;
      if (!SECTIONS.includes(strong.textContent.replace(/:\s*$/, "").trim())) return false;
      const rest = el.textContent.slice(strong.textContent.length).trim();
      return rest && rest !== "None recorded.";
    });
  }

  const state = new WeakMap(); // actions slot -> { row, notes, changes, editing }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }
  function button(text, cls, onClick) {
    const b = el("button", "desk-btn" + (cls ? " " + cls : ""), text);
    b.type = "button";
    b.addEventListener("click", onClick);
    return b;
  }

  function say(actions, text, undo) {
    let line = Array.from(actions.children).find((n) => n.classList.contains("ca-said"));
    if (!line) { line = el("p", "ca-said"); line.setAttribute("role", "status"); actions.prepend(line); }
    line.textContent = "";
    line.append(el("span", null, text));
    if (undo) line.append(button("Undo", null, undo));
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
      const notes = await bridge.invoke("call_history_notes", { call: s.row.id, company: s.row.companyId || null });
      if (prose && window.RichTimeline && window.RichTimeline.renderMarkdownInto) window.RichTimeline.renderMarkdownInto(prose, notes || "", null, {});
      await api.notes(actions, s.row, notes || "");
    } catch (_) {
      say(actions, "Saved. The notes could not be read again; reopen the call to see them.");
    }
  }

  async function changed(actions, answer, line) {
    await reread(actions);
    say(actions, line, answer.undone ? null : async () => {
      const back = await send(actions, { action: "undo", change: answer.change });
      if (back) { await reread(actions); say(actions, "Put back as it was."); }
    });
  }

  function editLine(actions, target, item) {
    const before = editable(item.raw);
    const holder = el("div", "ca-edit");
    const input = el("input");
    input.type = "text";
    input.value = before;
    input.setAttribute("aria-label", "Correct this line");
    const save = button("Save", "desk-btn--confirm", async () => {
      const after = input.value.trim();
      if (!after || after === before) { cancel(); return; }
      save.disabled = true;
      const answer = await send(actions, { action: "correct", item: item.raw, before, after });
      if (answer) await changed(actions, answer, "Fixed in the notes. The recording is unchanged.");
      else save.disabled = false;
    });
    const was = Array.from(target.childNodes);
    const cancel = () => { target.replaceChildren(...was); };
    input.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); save.click(); }
      if (e.key === "Escape") { e.preventDefault(); cancel(); }
    });
    holder.append(input, save, button("Cancel", null, cancel));
    target.replaceChildren(holder);
    input.focus();
    input.select();
  }

  function decorate(actions, target, item, changes) {
    target.classList.add("ca-line");
    for (const c of changes) {
      if (!c.undoneAt && item.raw.includes(c.after)) {
        const words = c.kind === "done" ? "Closed on your word, " + day.format(new Date(c.at)) + "." : "Corrected by you, " + day.format(new Date(c.at)) + ". The recording is unchanged.";
        const tag = el("em", "ca-tagline", words + " ");
        tag.append(button("Undo", "ca-link", async () => {
          const back = await send(actions, { action: "undo", change: c.id });
          if (back) { await reread(actions); say(actions, c.kind === "done" ? "Reopened. It reads open in the notes again." : "Put back as it was."); }
        }));
        target.append(tag);
      }
    }
    const acts = el("span", "ca-acts");
    if (item.section === "Your actions" && !item.raw.includes(DONE)) {
      acts.append(button("Done", null, async () => {
        const answer = await send(actions, { action: "done", item: item.raw });
        if (answer) await changed(actions, answer, "Closed on your word.");
      }));
    }
    acts.append(button("Correct", null, () => editLine(actions, target, item)));
    target.append(acts);
  }

  const api = {
    mount(actions, row) {
      if (!actions || !row) return;
      actions.textContent = "";
      actions.classList.add("ca-slot");
      state.set(actions, { row, notes: "", changes: [], busy: false });
    },
    async notes(actions, row, notes) {
      if (!actions || !row) return;
      if (!state.has(actions) || state.get(actions).row.id !== row.id) api.mount(actions, row);
      const s = state.get(actions);
      s.notes = notes || "";
      let changes = [];
      try {
        const read = await bridge.invoke("call_notes_changes", { call: row.id, company: row.companyId || null });
        if (read && read.status === "read") changes = read.changes || [];
      } catch (_) { /* no history: no Undo lines, every control still works */ }
      s.changes = changes;
      Array.from(actions.children).filter((n) => n.classList.contains("ca-list")).forEach((n) => n.remove());
      const items = itemsOf(s.notes);
      if (!items.length) return;
      const prose = actions.parentElement && actions.parentElement.querySelector(":scope > .tl-prose");
      const drawn = drawnLines(prose);
      if (drawn.length === items.length) {
        items.forEach((item, i) => decorate(actions, drawn[i], item, changes));
        return;
      }
      // The notes are drawn in a shape these lines do not follow: the same controls, one per item.
      const list = el("ul", "ca-list");
      for (const item of items) {
        const li = el("li", null, editable(item.raw));
        list.append(li);
        decorate(actions, li, item, changes);
      }
      actions.append(list);
    },
  };
  window.RichCallActions = api;
})();
