"use strict";

// The idle tip must not appear to point at a neighboring setting.
(function () {
  function place(target, bounds, words, width = 96) {
    if (!(width > 0 && target.width > 0 && target.height > 0) ||
        target.left < bounds.left || target.right > bounds.right ||
        target.top < bounds.top || target.bottom > bounds.bottom) return null;
    const mid = (target.top + target.bottom) / 2;
    const scale = width / 96;
    for (const size of [96, 84, 56]) {
      const w = size * scale, height = w * 162 / 290, top = mid - height / 2;
      for (const tip of ["left", "right"]) {
        const left = tip === "left" ? target.right + 8 : target.left - w - 8;
        if (left < bounds.left + 12 || left + w > bounds.right - 12 ||
            top < bounds.top || top + height > bounds.bottom) continue;
        if (words.some(r => left < r.right + 12 && left + w > r.left - 12 &&
            top < r.bottom + 1 && top + height > r.top - 1)) continue;
        return { left, top, tip, width: w, height };
      }
    }
    const w = 56 * scale, height = w * 162 / 290;
    const x = (target.left + target.right) / 2;
    const tip = x + w + 28 <= bounds.right ? "left" : "right";
    const left = Math.max(bounds.left + 8, Math.min(bounds.right - w - 8, tip === "left" ? x + 16 : x - w - 16));
    const down = bounds.bottom - target.bottom >= height + 20 || target.top - bounds.top < height + 20;
    const top = down ? target.bottom + 17 : target.top - height - 17;
    return { left, top, tip, width: w, height, leader: { x, y: down ? target.bottom + 5 : target.top - 5 } };
  }

  function find(panel, selector) {
    const matches = Array.from(panel.querySelectorAll(selector))
      .filter(n => n.getClientRects().length && !n.closest("[hidden], [inert]"));
    if (matches.length !== 1) return null;
    const button = matches[0];
    if (button.disabled || button.getAttribute("aria-disabled") === "true") return null;
    if (button.type === "checkbox") return { button, on: button.checked };
    const value = button.getAttribute("aria-checked") ?? button.getAttribute("aria-pressed");
    if (value === "true" || value === "false") return { button, on: value === "true" };
    if (button.getAttribute("role") === "switch" || value != null) return null;
    return { button };
  }

  // A later, validated correction from Rich replaces the router's offer.
  // Never put two different destinations behind identically named buttons.
  function offered(stream) {
    let current = null;
    for (const item of stream) {
      if (item.kind === "activity" && item.showControl) current = item.showControl;
    }
    return current;
  }

  // Only called on a person's press. The host resolves the approved ID
  // from the router or a successful display tool result. No prose or model selector.
  async function reveal({ id, panel, selector }) {
    let sheet;
    if (panel === "header") {
      sheet = document.getElementById("stage-header");
    } else if (panel === "settings") {
      window.RichSettings?.openMenu();
      sheet = document.getElementById("set-menu");
    } else if (panel === "richscribe") {
      sheet = await window.RichDictation?.showControl(id);
    } else if (panel === "richglance") {
      sheet = await window.RichGlanceSettings?.showControl();
    }
    if (!sheet || sheet.hidden) return null;
    const control = find(sheet, selector);
    if (!control) return null;
    control.button.scrollIntoView({ block: "center", behavior: "instant" });
    return { sheet, ...control };
  }

  function controlName(button, id) {
    const name = button.getAttribute("aria-label") || button.querySelector(".set-name")?.innerText;
    if (name) return name.trim();
    const ids = button.getAttribute("aria-labelledby") || "";
    const parts = ids.trim().split(/\s+/).filter(Boolean).map(key => {
      const part = button.ownerDocument.getElementById(key);
      if (!part) return "";
      const copy = part.cloneNode(true);
      copy.querySelectorAll(".md-state,.set-row-state,[hidden],[aria-hidden=true]").forEach(n => n.remove());
      return copy.textContent.trim();
    }).filter(Boolean);
    return parts.join(" · ") || button.labels?.[0]?.innerText || button.querySelector(".ef-label")?.innerText ||
      button.innerText || id.replaceAll("-", " ");
  }

  function visibleBottom(view, button, bottom) {
    const foot = view.querySelector(".sm-foot");
    if (!foot || foot.contains(button) || !foot.getClientRects().length) return bottom;
    return Math.min(bottom, foot.getBoundingClientRect().top);
  }

  function position(button, bounds, width) {
    if (!button.isConnected) return null;
    const target = button.getBoundingClientRect();
    if (!target.width || !target.height || target.left < bounds.left ||
        target.top < bounds.top || target.bottom > bounds.bottom || target.right > bounds.right) return null;
    const doc = button.ownerDocument;
    const x = target.left + target.width / 2, y = target.top + target.height / 2;
    // The docked note still sits at its previous location during a scroll.
    // Ignore only our overlay. Any other covering element invalidates the mark.
    const hit = doc.elementsFromPoint
      ? doc.elementsFromPoint(x, y).find(el => !el.closest(".vision-layer"))
      : doc.elementFromPoint(x, y);
    if (!hit || !button.contains(hit) && hit.closest?.("label")?.control !== button) return null;
    const row = button.closest(".dict-body, #set-menu, #stage-header");
    if (!row) return null;
    const words = [];
    const range = doc.createRange();
    const walker = doc.createTreeWalker(row, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode(); text; text = walker.nextNode()) {
      if (!text.textContent.trim() || button.contains(text)) continue;
      range.selectNodeContents(text);
      words.push(...range.getClientRects());
    }
    for (const other of row.querySelectorAll("button, input, select, [role='switch']")) {
      if (!button.contains(other) && !other.contains(button)) words.push(...other.getClientRects());
    }
    return { target, eye: place(target, bounds, words, width) };
  }

  function node(parent, cls, tag = "div", text = "") {
    const n = document.createElement(tag);
    n.className = cls;
    n.textContent = text;
    parent.appendChild(n);
    return n;
  }

  function move(n, x, y) {
    n.style.left = x + "px";
    n.style.top = y + "px";
  }

  function draw(eye, p, origin, still) {
    move(eye, p.left, p.top);
    const key = [p.tip, p.width, still].join();
    if (key === eye.dataset.shape && !origin) return;
    eye.dataset.shape = key;
    const art = window.RVEye;
    const animate = origin && !still;
    eye.innerHTML = art.svg({ w: p.width, look: animate ? "neutral" : p.tip,
      glance: "shift", blink: !still, halo: "split" });
    if (!animate) return;
    const dx = origin.left + origin.width / 2 - p.left - (p.tip === "right" ? p.width : 0);
    const dy = origin.top + origin.height / 2 - p.top - p.height / 2;
    eye.style.transformOrigin = p.tip + " center";
    eye.classList.add("arrive");
    eye.animate([
      { transform: "translate(" + dx + "px," + dy + "px) scale(1.5)" },
      { transform: "scale(1.5)", offset: .55 }, { transform: "scale(1)" }
    ], { duration: 900, easing: "ease-in-out" });
    const ball = eye.querySelector(".rv-ball");
    art.look(eye, p.tip);
    ball.animate([{ transform: "translateX(0)" }, { transform: ball.style.transform }],
      { delay: 470, duration: 380, fill: "backwards", easing: "ease-out" });
    art.blinkIn(eye, 950);
  }

  let dismiss, request = 0;
  function guide(spec, sheet, initial, from) {
    // Settings has its own stacking context above every window. Paint its
    // guide beside the menu there. Ordinary guides stay below Bust a bug.
    const host = spec.panel === "settings" ? sheet.closest(".settings") : null;
    const layer = node(host || document.body, "vision-layer");
    const ring = node(layer, "vision-mark");
    const eye = node(layer, "vision-tip");
    const line = node(layer, "vision-line");
    const note = node(layer, "vision-note");
    note.tabIndex = -1;
    const chip = node(note, "vision-chip");
    const label = node(note, "", "span");
    label.setAttribute("role", "status");
    const back = node(note, "", "button", "Take me there");
    const done = node(note, "", "button", "Got it");
    const ask = node(note, "", "button", "Ask a follow-up");
    const motion = matchMedia("(prefers-reduced-motion: reduce)");
    const watch = new AbortController();
    const events = { capture: true, signal: watch.signal };
    let frame, origin = from;
    function end() {
      watch.abort();
      changes.disconnect();
      sizes.disconnect();
      cancelAnimationFrame(frame);
      layer.remove();
      dismiss = null;
    }
    dismiss = end;
    done.onclick = () => {
      end();
      find(sheet, spec.selector)?.button.focus({ preventScroll: true });
    };
    ask.onclick = () => {
      end();
      if (spec.panel === "settings") window.RichSettings.close(false);
      else if (spec.panel === "richscribe") window.RichDictation.closeGuide();
      else if (spec.panel === "richglance") window.RichGlanceSettings.closeGuide();
      requestAnimationFrame(() => document.getElementById("input")?.focus());
    };
    back.onclick = () => find(sheet, spec.selector)?.button.scrollIntoView({
      block: "center", behavior: motion.matches ? "instant" : "smooth"
    });
    function paint() {
      frame = 0;
      if (!sheet.isConnected || sheet.hidden) return end();
      const current = find(sheet, spec.selector);
      if (!current) {
        const busy = sheet.querySelector(spec.selector);
        if (busy?.disabled) { layer.hidden = true; return; }
        return end();
      }
      layer.hidden = false;
      const { button, on } = current;
      const scale = parseFloat(getComputedStyle(document.documentElement).fontSize) / 16;
      const name = controlName(button, spec.id);
      const view = button.closest(".dict-body, #set-menu") || sheet;
      const box = view.getBoundingClientRect(), rect = button.getBoundingClientRect();
      const bounds = { left: 0, right: innerWidth, top: Math.max(box.top, 0), bottom: visibleBottom(view, button, Math.min(box.bottom, innerHeight)) };
      const up = rect.top < bounds.top;
      const away = up || rect.bottom > bounds.bottom;
      const pos = !away && position(button, bounds, 96 * scale);
      if (!away && !pos) return end();
      ring.hidden = eye.hidden = away;
      chip.hidden = back.hidden = !away;
      line.hidden = !pos?.eye?.leader;
      ask.hidden = away;
      note.classList.toggle("docked", away);
      const message = (away ? (up ? " is further up." : " is further down.") :
        on == null ? " is here." : " is " + (on ? "on" : "off") +
        (on === initial ? (button.getAttribute("role") === "switch" ? ". I haven’t touched it. The switch is yours." : ". I haven’t touched it.") : " now. You switched it."));
      if (label.textContent !== name.trim() + message) {
        const title = document.createElement("strong");
        title.textContent = name.trim();
        label.replaceChildren(title, document.createTextNode(message));
      }
      if (away) {
        draw(chip, { left: 0, top: 0, width: 56 * scale, tip: "neutral" }, null, motion.matches);
      } else {
        move(ring, rect.left - 5, rect.top - 5);
        ring.style.width = rect.width + 10 + "px";
        ring.style.height = rect.height + 10 + "px";
        ring.classList.toggle("round", button.getAttribute("role") === "switch");
        const p = pos.eye;
        draw(eye, p, origin, motion.matches);
        origin = null;
        if (p.leader) {
          const { x, y } = p.leader;
          const dx = p.left + (p.tip === "left" ? 0 : p.width) - x, dy = p.top + p.height / 2 - y;
          move(line, x, y - 1.5);
          line.style.width = Math.hypot(dx, dy) + "px";
          line.style.transform = "rotate(" + Math.atan2(dy, dx) + "rad)";
        }
      }
      // Prefer the unused side of the sheet over the setting’s explanation.
      const next = !away && pos.eye.tip === "left" && !pos.eye.leader
        ? pos.eye.left + pos.eye.width + 14 : null;
      const beside = next !== null && innerWidth - next >= 310 * scale;
      const room = innerWidth - (beside ? next : rect.right + 14) - 14;
      note.style.maxWidth = !away && room >= 300 * scale ? Math.min(room, 330 * scale) + "px" : "";
      const w = note.offsetWidth, h = note.offsetHeight;
      if (beside) {
        move(note, next, Math.max(8, Math.min(innerHeight - h - 8, pos.eye.top)));
        return;
      }
      const left = !away && room >= w ? rect.right + 14 : Math.min(innerWidth - w - 8, Math.max(8, rect.right - w));
      const below = away ? bounds.top + 6 : Math.max(rect.bottom, pos.eye.top + pos.eye.height) + 16;
      const above = away ? bounds.bottom - h - 6 : Math.min(rect.top, pos.eye.top) - h - 16;
      const y = (away ? up : below + h < innerHeight - 6) ? below : above;
      move(note, left, Math.max(6, y));
    }
    function schedule() { if (!frame) frame = requestAnimationFrame(paint); }
    const changes = new MutationObserver(schedule);
    changes.observe(sheet, { subtree: true, attributes: true, childList: true });
    const sizes = new ResizeObserver(schedule);
    sizes.observe(sheet);
    for (const type of ["scroll", "resize", "change", "animationend", "transitionend"]) {
      window.addEventListener(type, schedule, events);
    }
    motion.addEventListener("change", schedule, events);
    window.addEventListener("keydown", e => {
      if (e.key === "Escape") { e.preventDefault(); e.stopImmediatePropagation(); end(); }
    }, events);
    paint();
    if (note.isConnected) note.focus({ preventScroll: true });
  }

  // A sent picture has no safe list of adjacent controls or words. Keep
  // the eye in the margin, aligned with the exact line on the copy.
  function copyPosition(target, frame, scale, tip) {
    const width = 56 * scale, height = width * 162 / 290;
    const left = tip === "left" ? frame.right + 8 * scale : frame.left - width - 8 * scale;
    return { left, top: (target.top + target.bottom - height) / 2, width, height, tip };
  }

  function capture(lane, spec, user) {
    if (!user || user.pending || !user.turnId || !user.threadId) return;
    const section = node(lane, "vision-copy", "figure");
    const heading = node(section, "", "figcaption", "On this capture · " +
      new Date(user.createdAt).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }));
    const preview = node(section, "vision-copy-frame");
    const message = node(section, "", "p");
    const next = node(section, "vision-show", "button", "Capture the next step…");
    next.type = "button";
    next.onclick = () => window.RichBridge.invoke("glance_capture_open", {}).catch(() => {
      message.textContent = "RichGlance could not open.";
    });
    const failed = () => {
      preview.replaceChildren();
      message.textContent = "I couldn’t confirm the exact words on the picture you sent.";
    };
    async function load() {
      const { picture, boxes, mime } = await window.RichBridge.invoke("capture_mark", {
        threadId: user.threadId, turnId: user.turnId, line: spec.line
      });
      if (!section.isConnected) return;
      const img = node(preview, "", "img");
      img.alt = "Your capture";
      const bytes = Uint8Array.from(atob(picture), c => c.charCodeAt(0));
      const url = URL.createObjectURL(new Blob([bytes], { type: mime }));
      try {
        img.src = url;
        await img.decode();
      } finally { URL.revokeObjectURL(url); }
      if (!section.isConnected) return;
      const rings = boxes.map(([x,y,w,h]) => {
        const ring = node(preview, "vision-copy-target");
        Object.assign(ring.style, {left: x*100+"%",top:y*100+"%",width:w*100+"%",height:h*100+"%"});
        return ring;
      });
      function point(index, origin) {
        const target = rings[index];
        for (const ring of rings) { ring.hidden = ring !== target; ring.textContent = ""; }
        const eye = node(preview, "vision-tip");
        const [x,,w] = boxes[index];
        const tip = x + w / 2 < .33 ? "right" : "left";
        preview.dataset.tip = tip;
        const motion = matchMedia("(prefers-reduced-motion: reduce)");
        let from = origin;
        function placeOnCopy() {
          const box = preview.getBoundingClientRect(), t = target.getBoundingClientRect();
          if (!t.width || !box.width) return;
          const scale = parseFloat(getComputedStyle(document.documentElement).fontSize)/16;
          const p = copyPosition(t,box,scale,tip);
          draw(eye,p,from,motion.matches);
          move(eye,p.left-box.left,p.top-box.top);
          from = null;
        }
        const observe = new ResizeObserver(placeOnCopy);
        const seen = new IntersectionObserver(entries => {
          if (!entries.some(e => e.intersectionRatio >= .99)) return;
          seen.disconnect();
          placeOnCopy();
          observe.observe(preview);
        }, { threshold: .99 });
        seen.observe(target);
        message.textContent = "On the picture you sent. I can’t see changes in the other app.";
      }
      if (rings.length === 1) {
        point(0,heading.getBoundingClientRect());
      } else {
        message.textContent = "Two places match. Which one did you mean?";
        rings.forEach((ring,i) => {
          ring.textContent = String(i+1);
          const choose = node(message, "vision-show", "button", String(i+1));
          choose.type = "button";
          choose.onclick = () => {
            const origin = choose.getBoundingClientRect();
            message.replaceChildren();
            point(i,origin);
          };
        });
      }
    }
    const visible = new IntersectionObserver(entries => {
      if (!entries.some(e => e.isIntersecting)) return;
      visible.disconnect();
      load().catch(failed);
    });
    visible.observe(section);
  }

  function requestCapture(lane) {
    const button = node(lane, "vision-show", "button", "Capture a window…");
    button.type = "button";
    const note = node(lane, "vision-result");
    note.setAttribute("role", "status");
    button.onclick = async () => {
      button.disabled = true;
      try {
        await window.RichBridge.invoke("glance_capture_open", {});
        note.textContent = "";
      } catch {
        note.textContent = "RichGlance could not open.";
      } finally { button.disabled = false; }
    };
  }

  // The lane can be replaced on each word Rich writes. Keep the live
  // status on the turn and only repaint its current, connected element.
  const tasks = new Map();
  let latestDraft;
  // Progress carries no approval or page content. A late event cannot
  // reopen a receipt or put the Stop control in a different conversation.
  window.RichBridge?.listen?.("rich://vision-progress", ({payload}) => {
    const task = tasks.get("ledger:" + payload.thread + ":" + payload.turn);
    if (!task?.running) return;
    task.phase = payload.phase;
    if (!task.allowed) task.allowed = new Date().toLocaleTimeString([], {hour:"numeric",minute:"2-digit"});
    task.paint?.deref()?.();
  });

  function card(parent, tone, kicker) {
    const box = node(parent, "rv-card " + tone);
    if (kicker) {
      const head = node(box, "rv-kicker", "p");
      const mark = node(head, "rv-mark", "img");
      mark.src = "assets/app-icons/richvision-128.png";
      mark.alt = "";
      node(head, "", "b", "RichVision");
      node(head, "", "span", " · " + kicker);
    }
    return box;
  }

  function facts(parent, rows) {
    const body = node(parent, "rv-body");
    const dl = node(body, "rv-rows", "dl");
    for (const [key, value] of rows) {
      const row = node(dl, "");
      node(row, "", "dt", key);
      node(row, "", "dd", value);
    }
  }

  function resultCard(result, task, form, open, stop) {
    result.textContent = "";
    const read = task.read;
    if (task.running) {
      const phase = {
        pointer:["has your pointer","Reading the chart. Move the mouse to take it back."],
        checking:["let go","Your pointer is yours again. I’m checking the tooltip."],
        writing:["let go","I’m checking the new TextEdit draft."],
        filling:["is filling the form","I’ll check each value before going on."]
      }[task.phase] || ["is preparing", form ? "Choose the record and review the changes." : "Choose the chart and review what goes to Anthropic."];
      const box = card(result, "", phase[0]);
      node(box, "rv-lead", "p", task.status || phase[1]);
      node(box, "rv-acts", "p").appendChild(stop);
      node(box, "rv-foot", "p", "Esc interrupts. Press twice within one second to stop all visual work.");
      return;
    }
    if (task.allowed) {
      const grant = card(result, "rv-quiet");
      node(grant, "rv-note", "p", "✓ You allowed this once at " + task.allowed +
        (form ? ". Text fields only. No button press." : ". One hover, no click."));
    }
    if (!read) {
      if (!task.status) return;
      const box = card(result, task.refusal ? "rv-warn" : "rv-quiet", task.refusal ? "stopped" : "");
      node(box, "rv-lead", "p", task.status);
      if (task.refusal) node(box, "rv-foot", "p", "Nothing continues by itself.");
      return;
    }
    if (form) {
      const box = card(result, read.kept ? "rv-quiet" : "rv-done", read.kept ? "kept as a draft here" : "checked the form");
      node(box, "rv-lead", "p", read.kept ? "Kept here. Nothing was typed into the form." :
        read.edits.length ? "I checked each change on the page." : "All the requested values already match.");
      if (read.record) node(box, "rv-note", "p", "Record · " + read.record);
      const table = node(box, "rv-fields", "table");
      const tr = node(table, "", "tr");
      for (const h of ["Field",read.kept ? "Draft" : "Is now","State"]) node(tr,"","th",h);
      for (const [index, field] of read.form.fields.entries()) {
        const row = node(table, "", "tr");
        node(row,"","th",field.name);
        node(row,"","td",field.to);
        node(row,"","td",read.kept ? "Draft only" : read.edits.includes(index) ? "Read back from the form" : "Already so");
      }
      node(box, "rv-foot", "p", read.kept ? "Only in RichOS" + (read.form.record ? " · " + read.form.record : "") : read.detail);
      return;
    }
    const sentence = node(result, "rv-sentence", "p");
    node(sentence,"","span",read.series + " for " + read.period + ": ");
    node(sentence,"","strong",read.displayed);
    node(sentence,"","span",". It’s in a new TextEdit draft.");
    const box = card(result,"rv-done");
    // The draft and sentence keep the exact printed value. Only the
    // receipt splits a recognizable leading currency into its own row.
    const prefix = /^(\(?[+−-]?\s*)(\p{Sc}|[A-Z]{3})\s*(?=\p{Nd})/u.exec(read.displayed);
    const currency = prefix && (prefix[2].length === 1 || Intl.supportedValuesOf?.("currency").includes(prefix[2]))
      ? prefix[2] : "";
    const amount = currency ? prefix[1] + read.displayed.slice(prefix[0].length) : read.displayed;
    facts(box,[["Period",read.period],["Amount",amount],
      ...(currency ? [["Currency",currency]] : []),
      ["Source",read.site + " · " + read.series],["Checked",read.line
        ? "The tooltip reads “" + read.line + "”. I read back the new draft."
        : "I checked the figure on the tooltip and read back the new draft."]]);
    if (task === latestDraft) node(box, "rv-acts","p").appendChild(open);
    node(box,"rv-foot","p","I didn’t edit any other document. The draft is unsaved. Keeping it is up to you.");
    if (task.openNote) node(box,"rv-blocked","p",task.openNote);
  }

  function restore(thread, rows) {
    for (const row of rows) {
      if (!row.chartTurn || row.turnRef !== "ledger:" + thread + ":" + row.chartTurn) continue;
      const key = row.turnRef;
      const task = tasks.get(key) || {};
      if (task.running || task.complete) continue;
      // Preserve the live reason for a refusal. The generic recovery
      // receipt is a fallback after relaunch or a lost command reply.
      if (!task.refusal) task.status = row.detail;
      task.complete = ["settled", "interrupted", "failed"].includes(row.state);
      task.registered = true;
      tasks.set(key, task);
      task.paint?.deref()?.();
    }
  }
  function visualTask(lane, user, form) {
    if (!user?.turnId || !user.threadId || user.pending) return;
    const { threadId, turnId } = user;
    const key = "ledger:" + threadId + ":" + turnId;
    const task = tasks.get(key) || {};
    tasks.set(key,task);
    const button = node(lane, "vision-show", "button", form ? "Choose record" : "Choose chart");
    button.type = "button";
    const result = node(lane, "vision-result", "div");
    result.setAttribute("role", "status");
    const open = node(lane, "desk-btn desk-btn--primary vision-open-draft", "button", "Open draft");
    open.type = "button";
    const stop = node(lane, "desk-btn vision-stop", "button", "Stop");
    stop.type = "button";
    stop.onclick = async () => {
      if (!task.running) return;
      const ended = await window.RichBridge.invoke("vision_stop", {}).catch(() => false);
      if (!ended && task.running) {
        task.status = "Use the floating Stop button or press Esc.";
        task.paint.deref()?.();
      }
    };
    function paint() {
      resultCard(result, task, form, open, stop);
      stop.hidden = !task.running;
      button.hidden = !!task.running || !!task.complete || !!task.registered;
      button.disabled = !!task.running;
      open.hidden = task !== latestDraft;
      open.disabled = !!task.opening;
    }
    task.paint = new WeakRef(paint);
    paint();
    open.onclick = async () => {
      if (task !== latestDraft || task.opening) return;
      task.opening = true;
      task.paint.deref()?.();
      const ok = await window.RichBridge.invoke("vision_open_draft", {threadId,turnId}).catch(() => false);
      task.opening = false;
      // A window manager refusal says nothing about whether the draft
      // exists. A second press can only reveal the same verified window.
      task.openNote = ok ? "" : "\nI couldn’t bring that draft forward. Check TextEdit or try Open draft again.";
      task.paint.deref()?.();
    };
    button.onclick = async () => {
      if (task.running || task.complete || task.registered) return;
      // A fresh selection supersedes a preflight refusal or cancellation.
      // Never leave "No chart shared" visible after a subsequent Send.
      task.allowed = task.phase = task.read = task.status = null;
      task.refusal = false;
      task.running = true;
      paint();
      try {
        const light = document.documentElement?.dataset.theme === "light";
        task.read = form
          ? await window.RichBridge.invoke("vision_form", { threadId, turnId, light })
          : await window.RichBridge.invoke("vision_chart", { threadId, turnId, light });
        task.complete = true;
        if (!form) {
          const old = latestDraft;
          latestDraft = task;
          old?.paint?.deref()?.();
        }
      } catch (e) {
        task.refusal = true;
        task.status = String(e);
      } finally {
        task.running = false;
        task.paint.deref()?.();
      }
    };
  }

  function offer(lane, stream, user) {
    const spec = offered(stream);
    if (!spec) return;
    if (spec.panel === "request") return requestCapture(lane);
    if (spec.panel === "capture") return capture(lane, spec, user);
    if (spec.panel === "chart" || spec.panel === "form") return visualTask(lane, user, spec.panel === "form");
    if (spec.panel === "settings") {
      // The menu itself stays closed until a press. Check the current
      // installation's mounted rows without opening or changing anything.
      const menu = document.getElementById("set-menu");
      const rows = menu?.querySelectorAll(spec.selector);
      if (rows?.length !== 1 || rows[0].disabled || rows[0].matches("[hidden]") ||
          rows[0].parentElement?.closest("#set-menu [hidden]")) return;
    }
    const show = node(lane, "vision-show", "button", "Show me");
    show.type = "button";
    if (spec.id === "richscribe-learn-spelling") {
      // RichScribe draws this switch only with automatic cleanup on.
      // Ask for the same read-only state before offering the shortcut.
      show.hidden = true;
      window.RichBridge.invoke("dictation_automatic_cleanup", {on:null}).then(state => {
        show.hidden = state?.enabled !== true;
      }).catch(() => { show.hidden = true; });
    }
    show.onclick = async () => {
      const serial = ++request;
      dismiss?.();
      const from = show.getBoundingClientRect();
      const current = await reveal(spec);
      if (serial !== request) return;
      if (current) guide(spec, current.sheet, current.on, from);
      else {
        const status = document.createElement("span");
        status.setAttribute("role","status");
        status.textContent = "That control isn’t available here.";
        show.replaceWith(status);
      }
    };
  }

  window.RichVisionGuide = { find, position, place, copyPosition, reveal, offered, offer, draw, controlName, visibleBottom, restore };
})();
