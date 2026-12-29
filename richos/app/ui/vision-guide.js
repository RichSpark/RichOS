"use strict";

// The idle tip must not appear to point at a neighboring setting.
(function () {
  // The eye level with its target, one corner touching it. `busy(l, t, r, b)` says whether
  // anything a person reads or presses is in that box.
  function beside(target, bounds, busy, scale, sizes, gap, idle) {
    const mid = (target.top + target.bottom) / 2;
    for (const size of sizes) {
      const width = size * scale, height = width * 162 / 290, top = mid - height / 2;
      for (const tip of ["left", "right"]) {
        const left = tip === "left" ? target.right + gap : target.left - width - gap;
        if (left < bounds.left + idle || left + width > bounds.right - idle ||
            top < bounds.top || top + height > bounds.bottom) continue;
        if (busy(left - idle, top - 1, left + width + idle, top + height + 1)) continue;
        return { left, top, tip, width, height };
      }
    }
    return null;
  }

  // No room at either end. Take the nearest free spot and join its corner to the target
  // with a line that keeps off the words.
  function near(target, bounds, busy, scale, gap, reach) {
    const width = 56 * scale, height = width * 162 / 290;
    const edge = { left: target.left - gap, top: target.top - gap, right: target.right + gap, bottom: target.bottom + gap };
    let best = null;
    const from = { x: Math.max(bounds.left + 4, edge.left - reach - width), y: Math.max(bounds.top, edge.top - reach - height) };
    const to = { x: Math.min(bounds.right - width - 4, edge.right + reach), y: Math.min(bounds.bottom - height, edge.bottom + reach) };
    for (let top = from.y; top <= to.y; top += 4) {
      for (let left = from.x; left <= to.x; left += 4) {
        if (left < edge.right + 2 && left + width > edge.left - 2 && top < edge.bottom + 2 && top + height > edge.top - 2) continue;
        if (busy(left - 4, top - 1, left + width + 4, top + height + 1)) continue;
        for (const tip of ["left", "right"]) {
          const x = tip === "left" ? left : left + width, y = top + height / 2;
          const leader = { x: Math.max(edge.left, Math.min(edge.right, x)), y: Math.max(edge.top, Math.min(edge.bottom, y)) };
          const length = Math.hypot(x - leader.x, y - leader.y);
          if (length > reach || best && length >= best.cost) continue;
          let cost = length;
          for (let step = 4; step < length; step += 4) {
            const u = leader.x + (x - leader.x) * step / length, v = leader.y + (y - leader.y) * step / length;
            if (busy(u - 2, v - 2, u + 2, v + 2)) cost += 40;
          }
          if (best && cost >= best.cost) continue;
          best = { cost, left, top, tip, width, height, ...(length > 6 ? { leader } : {}) };
        }
      }
    }
    if (best) delete best.cost;
    return best;
  }

  function over(rects) {
    return (l, t, r, b) => rects.some(q => l < q.right && r > q.left && t < q.bottom && b > q.top);
  }

  // The part of a long row that names it, up to the first wide blank.
  function named(parts) {
    const all = [...parts].sort((a, b) => a.left - b.left);
    const box = all.length ? { left: all[0].left, right: all[0].right, top: all[0].top, bottom: all[0].bottom } : null;
    let rest = all.slice(1);
    while (rest.length && rest[0].left <= box.right + 28) {
      const next = rest.shift();
      box.right = Math.max(box.right, next.right);
      box.top = Math.min(box.top, next.top);
      box.bottom = Math.max(box.bottom, next.bottom);
    }
    return box && { box, rest };
  }

  function place(target, bounds, words, width = 96, parts = [], sheet = bounds, wide = bounds) {
    if (!(width > 0 && target.width > 0 && target.height > 0) ||
        target.left < bounds.left || target.right > bounds.right ||
        target.top < bounds.top || target.bottom > bounds.bottom) return null;
    const scale = width / 96, sizes = [96, 84, 56];
    const end = beside(target, sheet, over(words), scale, sizes, 8, 12);
    if (end) return end;
    // A row as wide as its column has its free space inside it, after its name.
    const name = named(parts);
    if (name) {
      const { box, rest } = name;
      const eye = beside(box, sheet, over([...words, ...rest]), scale, sizes, 8, 12) ||
        // The row's own arrow is neither its name nor its value.
        beside(box, sheet, over([...words, ...rest.filter(r => !r.drawn)]), scale, [56], 8, 4);
      if (eye) return { ...eye, ring: { ...box, width: box.right - box.left, height: box.bottom - box.top } };
    }
    // Beside the panel, when nothing in it is free.
    const outside = beside(target, bounds, over(words), scale, sizes, 8, 12);
    if (outside) return outside;
    const free = near(target, wide, over([...words, ...parts]), scale, 5, 200 * scale);
    if (free) return free;
    // Every spot is taken. The eye is still shown, beside its target.
    const w = 56 * scale, height = w * 162 / 290;
    const x = (target.left + target.right) / 2;
    const tip = x + w + 28 <= bounds.right ? "left" : "right";
    const left = Math.max(bounds.left + 8, Math.min(bounds.right - w - 8, tip === "left" ? x + 16 : x - w - 16));
    const down = bounds.bottom - target.bottom >= height + 20 || target.top - bounds.top < height + 20;
    const top = down ? target.bottom + 17 : target.top - height - 17;
    return { left, top, tip, width: w, height, leader: { x, y: down ? target.bottom + 5 : target.top - 5 } };
  }

  // Every word and control in view that is not in the panel: the window's header, the list of
  // chats, the conversation beside the panel. What the panel hides takes no room.
  function around(panel) {
    const found = [], range = document.createRange();
    const add = (n, rects) => {
      for (const r of rects) {
        const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2;
        if (!r.width || x < 0 || y < 0 || x > innerWidth || y > innerHeight) continue;
        const top = document.elementsFromPoint(x, y).find(el => !el.closest(".vision-layer"));
        if (top && (top.contains(n) || n.contains(top))) found.push({ left: r.left, top: r.top, right: r.right, bottom: r.bottom });
      }
    };
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, n => {
      if (n.nodeType === Node.TEXT_NODE) return n.textContent.trim() ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
      if (n === panel || n.matches(".vision-layer, script, style")) return NodeFilter.FILTER_REJECT;
      if (n.matches(".tl-turn")) {
        const box = n.getBoundingClientRect();
        if (box.bottom < 0 || box.top > innerHeight) return NodeFilter.FILTER_REJECT;
      }
      return n.matches("button, input, select, [role='switch']") || n.matches("textarea") ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
    });
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (n.nodeType === Node.TEXT_NODE) {
        range.selectNodeContents(n);
        add(n.parentElement, range.getClientRects());
      } else add(n, n.getClientRects());
    }
    return found;
  }

  // Where the note covers nothing, as close to the eye as that allows.
  function room(width, height, anchor, taken, view, sheet) {
    const busy = over(taken);
    let best = null;
    for (let top = 6; top + height <= view.height - 6; top += 6) {
      for (let left = 8; left + width <= view.width - 8; left += 6) {
        const dx = Math.max(anchor.left - left - width, left - anchor.right, 0);
        const dy = Math.max(anchor.top - top - height, top - anchor.bottom, 0);
        const cost = Math.hypot(dx, dy) + Math.abs(top - anchor.top) / 10 +
          (left < sheet.left || left + width > sheet.right || top < sheet.top || top + height > sheet.bottom ? 400 : 0);
        if (best && cost >= best.cost || busy(left - 6, top - 4, left + width + 6, top + height + 4)) continue;
        best = { cost, left, top };
      }
    }
    return best;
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

  function position(button, bounds, width, outside = []) {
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
    // A checkbox and the words beside it are one thing to a person.
    const label = button.type === "checkbox" && button.getAttribute("role") !== "switch" && button.labels?.[0];
    const mine = n => button.contains(n) || label && label.contains(n);
    const words = [], parts = [];
    const view = row.getBoundingClientRect(), foot = row.querySelector(".sm-foot");
    const floor = foot ? foot.getBoundingClientRect().top : view.bottom;
    // Rows scrolled out of the panel or under its foot take no room.
    const add = (n, rects, drawn) => {
      const bottom = foot?.contains(n) ? view.bottom : floor;
      for (const r of rects) if (r.width && r.height && r.bottom > view.top && r.top < bottom) {
        const { left, top, right, bottom } = r;
        (mine(n) ? parts : words).push({ left, top, right, bottom, drawn });
      }
    };
    const range = doc.createRange();
    const walker = doc.createTreeWalker(row, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode(); text; text = walker.nextNode()) {
      if (!text.textContent.trim() || text.parentElement.checkVisibility?.({ visibilityProperty: true, opacityProperty: true }) === false) continue;
      range.selectNodeContents(text);
      add(text, range.getClientRects());
    }
    for (const other of row.querySelectorAll("button, input, select, [role='switch']")) {
      if (!other.contains(button) && !button.contains(other) && other !== button) add(other, other.getClientRects());
    }
    for (const drawn of button.querySelectorAll("*")) {
      if (!drawn.childElementCount && !drawn.textContent.trim()) add(drawn, drawn.getClientRects(), true);
    }
    const said = label && parts.length ? join(...parts) : null;
    const own = said && Math.max(said.left - target.right, target.left - said.right) <= 16 &&
      said.top >= bounds.top && said.bottom <= bounds.bottom && said.right <= bounds.right;
    const whole = own ? join(target, said) : target;
    return { target: whole, words, parts, eye: place(whole, bounds, [...words, ...outside], width, button.matches("button") ? parts : [],
        { ...bounds, left: Math.max(bounds.left, view.left), right: Math.min(bounds.right, view.right) },
        // Under the header there is the whole window.
        row.id === "stage-header" ? { ...bounds, bottom: innerHeight } : bounds) };
  }

  function join(...rects) {
    const left = Math.min(...rects.map(r => r.left)), right = Math.max(...rects.map(r => r.right));
    const top = Math.min(...rects.map(r => r.top)), bottom = Math.max(...rects.map(r => r.bottom));
    return { left, top, right, bottom, width: right - left, height: bottom - top };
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

  function connect(line, p) {
    const { x, y } = p.leader;
    const dx = p.left + (p.tip === "left" ? 0 : p.width) - x, dy = p.top + p.height / 2 - y;
    move(line, x, y - (parseFloat(line.style.height) || 3) / 2);
    line.style.width = Math.hypot(dx, dy) + "px";
    line.style.transform = "rotate(" + Math.atan2(dy, dx) + "rad)";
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
    let frame, origin = from, held = true, tried = false, outside = null;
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
      const box = view.getBoundingClientRect();
      let rect = button.getBoundingClientRect();
      const bounds = { left: 0, right: innerWidth, top: Math.max(box.top, 0), bottom: visibleBottom(view, button, Math.min(box.bottom, innerHeight)) };
      // Rows still filling in as the panel opens can push the control away. Until the person
      // scrolls, one press is enough to stay on it.
      if (held && (rect.top < bounds.top || rect.bottom > bounds.bottom)) {
        button.scrollIntoView({ block: "center", behavior: "instant" });
        tried = false;
        rect = button.getBoundingClientRect();
      }
      const up = rect.top < bounds.top;
      const away = up || rect.bottom > bounds.bottom;
      // Nothing beside the open panel moves until the window does.
      outside ||= around(view);
      let pos = !away && position(button, bounds, 96 * scale, outside);
      if (!away && !pos?.eye) return end();
      ring.hidden = eye.hidden = away;
      chip.hidden = back.hidden = !away;
      line.hidden = true;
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
        note.classList.remove("strip");
        note.style.maxWidth = "";
        const w = note.offsetWidth, h = note.offsetHeight;
        move(note, Math.min(innerWidth - w - 8, Math.max(8, rect.right - w)), Math.max(6, up ? bounds.top + 6 : bounds.bottom - h - 6));
        return;
      }
      // A place for the note that covers nothing at all, in the shape that stays closest.
      const header = document.getElementById("stage-header")?.getBoundingClientRect();
      const place = (pos, others) => {
        const mark = pos.eye.ring || pos.target, eye = join({ left: pos.eye.left, top: pos.eye.top,
          right: pos.eye.left + pos.eye.width, bottom: pos.eye.top + pos.eye.height });
        const shown = join({ left: mark.left - 5, top: mark.top - 5, right: mark.right + 5, bottom: mark.bottom + 5 }, eye);
        const taken = [...pos.words, ...pos.parts, shown, ...others, ...(header && spec.panel !== "header" ? [header] : [])];
        const shape = width => {
          note.classList.toggle("strip", !width);
          note.style.maxWidth = width ? width * scale + "px" : "";
        };
        let best = null;
        for (const width of [330, 290, 240, 0]) {
          shape(width);
          const spot = room(note.offsetWidth, note.offsetHeight, eye, taken, { width: innerWidth, height: innerHeight }, box);
          // A line of its own only where the usual note would stand clearly farther off.
          if (spot && (!best || spot.cost + (width ? 20 : 60) < best.cost)) best = { ...spot, shape: width };
        }
        shape(best ? best.shape : 330);
        if (best) return best;
        const h = note.offsetHeight, below = shown.bottom + 12;
        return others.length ? null : { left: Math.min(innerWidth - note.offsetWidth - 8, Math.max(8, shown.left)),
          top: below + h < innerHeight ? below : Math.max(6, shown.top - h - 12) };
      };
      let spot = place(pos, outside);
      // Another part of a long panel can have the room this one lacks.
      if (!spot && held && !tried) {
        tried = true;
        const home = view.scrollTop;
        for (const by of [0, view.scrollHeight, home - 120, home + 120, home - 240, home + 240]) {
          view.scrollTop = by;
          const now = button.getBoundingClientRect();
          const there = now.top >= bounds.top && now.bottom <= bounds.bottom && position(button, bounds, 96 * scale, outside);
          if (there && there.eye && (spot = place(there, outside))) { pos = there; break; }
        }
        if (!spot) view.scrollTop = home;
      }
      // Never over a setting or the header, whatever else has to give.
      spot ||= place(pos, []);
      const mark = pos.eye.ring || pos.target;
      move(ring, mark.left - 5, mark.top - 5);
      ring.style.width = mark.width + 10 + "px";
      ring.style.height = mark.height + 10 + "px";
      ring.classList.toggle("round", button.getAttribute("role") === "switch");
      draw(eye, pos.eye, origin, motion.matches);
      origin = null;
      line.hidden = !pos.eye.leader;
      if (pos.eye.leader) connect(line, pos.eye);
      move(note, spot.left, spot.top);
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
    window.addEventListener("resize", () => { outside = null; }, events);
    for (const type of ["wheel", "touchmove", "pointerdown", "keydown"]) {
      window.addEventListener(type, () => { held = false; }, events);
    }
    window.addEventListener("keydown", e => {
      if (e.key === "Escape") { e.preventDefault(); e.stopImmediatePropagation(); end(); }
    }, events);
    paint();
    if (note.isConnected) note.focus({ preventScroll: true });
  }

  // The part of the picture around a mark, large enough to read and wide enough for the
  // whole phrase and the eye. Never smaller than the whole picture in the same width.
  // `tall` is how high the letters are in the picture, `eye` the room kept beside the phrase and
  // `high` the height it usually has. A passage of many lines gets the height it needs.
  function cropFor(box, size, width, rem, tall, eye = 5.5, high = 12) {
    const [x, y, w, h] = box;
    const fit = width / size.width;
    const readable = rem / tall, whole = (width - eye * rem) / (w * size.width);
    const zoom = Math.max(fit, Math.min(readable, whole));
    const height = Math.min(size.height * zoom, Math.max(high * rem, h * size.height * zoom + 4 * rem));
    const start = (middle, all, shown) => Math.max(0, Math.min(all - shown, middle - shown / 2));
    return { zoom, width, height, left: start((x + w / 2) * size.width * zoom, size.width * zoom, width),
      top: start((y + h / 2) * size.height * zoom, size.height * zoom, height) };
  }

  // Which pixels of the shown part carry something: words, edges, drawings. Flat color is free.
  // Counted once into a table, so how much stands in any box is one look.
  function inked(data, width, height) {
    const sum = new Uint32Array((width + 1) * (height + 1));
    const far = (i, j) => Math.abs(data[i] - data[j]) + Math.abs(data[i + 1] - data[j + 1]) + Math.abs(data[i + 2] - data[j + 2]) > 36;
    for (let y = 0; y < height; y++) {
      for (let x = 0, line = 0; x < width; x++) {
        const i = (y * width + x) * 4;
        if (x + 1 < width && far(i, i + 4) || y + 1 < height && far(i, i + width * 4)) line++;
        sum[(y + 1) * (width + 1) + x + 1] = sum[y * (width + 1) + x + 1] + line;
      }
    }
    return (l, t, r, b) => {
      const at = (n, most) => Math.max(0, Math.min(most, Math.round(n)));
      const x = at(l, width), y = at(t, height), u = at(r, width), v = at(b, height);
      return sum[v * (width + 1) + u] - sum[y * (width + 1) + u] - sum[v * (width + 1) + x] + sum[y * (width + 1) + x];
    };
  }

  // The recognized box can be twice as high as its letters. Look at the rows they really take:
  // how high the letters are, where they end and which columns are blank.
  function lettersIn(img, box) {
    const left = box[0] * img.naturalWidth, top = box[1] * img.naturalHeight;
    const width = Math.max(1, Math.round(box[2] * img.naturalWidth)), height = Math.max(1, Math.round(box[3] * img.naturalHeight));
    const canvas = document.createElement("canvas");
    canvas.width = width;
    canvas.height = height;
    const pen = canvas.getContext("2d", { willReadFrequently: true });
    pen.drawImage(img, -left, -top);
    const data = pen.getImageData(0, 0, width, height).data;
    // The paper is the color most pixels have. Whatever differs from it is a letter.
    const seen = new Map();
    let paper = 0, most = 0;
    for (let i = 0; i < data.length; i += 4) {
      const color = data[i] >> 4 << 8 | data[i + 1] >> 4 << 4 | data[i + 2] >> 4, count = (seen.get(color) || 0) + 1;
      seen.set(color, count);
      if (count > most) { most = count; paper = i; }
    }
    const [r, g, b] = [data[paper], data[paper + 1], data[paper + 2]];
    const letter = i => Math.abs(data[i] - r) + Math.abs(data[i + 1] - g) + Math.abs(data[i + 2] - b) > 120;
    const rows = Array.from({ length: height }, (_, y) => {
      let count = 0;
      for (let x = 0; x < width; x++) if (letter((y * width + x) * 4)) count++;
      return count;
    });
    let from = height >> 1, to = from;
    while (from > 0 && rows[from - 1]) from--;
    while (to < height && rows[to]) to++;
    let tall = to - from, base = to;
    if (!from || to === height) {
      // Lines that stand close run into each other. The small letters are the band with the
      // most ink, about half as high as a whole one, and end where the letters stand.
      const near = Math.max(1, Math.round(height / 14));
      const even = rows.map((_, y) => rows.slice(Math.max(0, y - near), y + near + 1).reduce((sum, n) => sum + n, 0) / (Math.min(height, y + near + 1) - Math.max(0, y - near)));
      const inner = even.slice(height >> 2, height - (height >> 2)), full = Math.max(...inner);
      let up = (height >> 2) + inner.indexOf(full), down = up;
      while (up > 0 && even[up - 1] > full * .65) up--;
      while (down < height && even[down] > full * .65) down++;
      tall = Math.min(height, (down - up) * 2);
      base = down;
    }
    const busy = (l, r) => {
      for (let y = from; y < to; y++) for (let x = Math.max(0, Math.floor(l)); x < Math.min(width, r); x++) if (letter((y * width + x) * 4)) return true;
      return false;
    };
    return { tall: Math.max(4, tall), base: base / height, busy, width };
  }

  // A passage as long as a whole line of a page would shrink until nobody can read it.
  // Show it in as many parts as it takes, cut between two words.
  function parts(box, letters, count) {
    const { tall, busy, width } = letters, blank = Math.max(2, tall * .2), cuts = [0];
    for (let i = 1; i < count; i++) {
      const middle = i * width / count;
      let cut = middle;
      for (let step = 0; step < width / count / 3; step++) {
        const at = [middle - step, middle + step].find(x => !busy(x, x + blank));
        if (at !== undefined) { cut = at + blank / 2; break; }
      }
      cuts.push(cut);
    }
    cuts.push(width);
    const [x, y, w, h] = box;
    return cuts.slice(1).map((end, i) => [x + w * cuts[i] / width, y, w * (end - cuts[i]) / width, h]);
  }

  // Under the words and above whatever comes next: in the first empty rows below the phrase,
  // no thicker than they are. Where letters of two lines reach into each other there is no
  // empty row: the line then takes the emptiest ones and leaves out every letter.
  function underline(mark, busy, height) {
    // From where the letters stand down to where the next line can begin.
    const middle = Math.round(mark.base ?? (mark.top + mark.bottom) / 2);
    const last = Math.min(height, Math.round(mark.base ? mark.base + mark.tall / 2 : mark.bottom + 2));
    const width = mark.right - mark.left;
    const line = (top, thick, parts, bare) => ({ left: mark.left, right: mark.right, top, bottom: top + thick, width, height: thick, parts, bare });
    for (let y = middle; y < last; y++) {
      if (busy(mark.left, y, mark.right, y + 1)) continue;
      let end = y + 1;
      while (end < y + 8 && end < height && !busy(mark.left, end, mark.right, end + 1)) end++;
      const thick = Math.min(3, end - y), edge = end - y >= 5;
      return line(y + (edge ? Math.min(2, (end - y - thick) / 2) : 0), thick, [[0, width]], !edge);
    }
    let best = null;
    for (let y = middle; y + 3 <= last; y++) {
      const parts = [];
      let free = 0;
      for (let x = 0; x < width; x++) {
        if (busy(mark.left + x - 1, y, mark.left + x + 2, y + 3)) continue;
        if (parts.length && parts.at(-1)[1] === x) parts.at(-1)[1]++; else parts.push([x, x + 1]);
        free++;
      }
      if (!best || free > best.free) best = { free, y, parts };
    }
    return best ? line(best.y, 3, best.parts.filter(([a, b]) => b - a > 2), true) : line(middle, 1, [], true);
  }

  // The eye on a picture: its corner on the end of the line under the words, else the nearest
  // empty spot with a line to it, else beside the picture on the line's own level.
  function onPicture(line, frame, busy, scale) {
    const free = beside(line, frame, busy, scale, [84, 56], 1, 3) || near(line, frame, busy, scale, 0, 260 * scale);
    if (free) return free;
    const width = 56 * scale, height = width * 162 / 290, y = (line.top + line.bottom) / 2;
    const tip = frame.right - line.right <= line.left - frame.left ? "left" : "right";
    return { left: tip === "left" ? frame.right + 4 : frame.left - width - 4, top: y - height / 2, width, height, tip,
      leader: { x: tip === "left" ? line.right : line.left, y } };
  }

  // The whole picture as it was sent, in the same window as Look at it before Send.
  function wholePicture(img, opener) {
    const dialog = node(document.body, "vision-preview", "dialog");
    dialog.setAttribute("aria-label", img.alt);
    dialog.appendChild(img.cloneNode()).removeAttribute("style");
    const done = node(dialog, "vision-show", "button", "Done");
    done.type = "button";
    done.onclick = () => dialog.close();
    dialog.onclose = () => { dialog.remove(); opener.focus({ preventScroll: true }); };
    dialog.showModal();
  }

  // The answer's lane is rebuilt as its record changes. The same marks stay the same
  // picture on the page: no second reading, no second arrival and no jump.
  let lastCapture = { key: "", section: null };
  function capture(lane, marks, user) {
    if (!user || user.pending || !user.turnId || !user.threadId) return;
    const lines = [...new Set(marks.map(m => m.line))];
    const key = JSON.stringify([user.threadId, user.turnId, lines]);
    if (lastCapture.key === key) { lane.appendChild(lastCapture.section); return; }
    const section = node(lane, "vision-copy", "figure");
    lastCapture = { key, section };
    const heading = node(section, "", "figcaption", "On this capture · " +
      new Date(user.createdAt).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }));
    for (const line of lines) mark(section, line, user, heading);
    // Only someone being taken through steps in another app needs the next picture.
    if (!marks.some(m => m.steps)) return;
    const note = node(section, "", "p", "On the picture you sent. I can’t see changes in the other app.");
    const next = node(section, "vision-show", "button", "Capture the next step…");
    next.type = "button";
    next.onclick = () => window.RichBridge.invoke("glance_capture_open", {}).catch(() => {
      note.textContent = "RichGlance could not open.";
    });
  }

  function mark(section, line, user, heading) {
    const preview = node(section, "vision-copy-frame");
    const message = node(section, "", "p");
    const failed = () => {
      preview.remove();
      message.textContent = "I couldn’t find “" + line + "” on the picture you sent.";
    };
    async function load() {
      const { picture, boxes, mime } = await window.RichBridge.invoke("capture_mark", {
        threadId: user.threadId, turnId: user.turnId, line
      });
      if (!section.isConnected) return;
      const img = document.createElement("img");
      img.alt = "Your capture";
      img.src = "data:" + mime + ";base64," + picture;
      await img.decode();
      if (!section.isConnected) return;
      function framed(preview, img) {
        const crop = node(preview, "vision-copy-crop", "button");
        crop.type = "button";
        crop.title = "Look at it";
        crop.setAttribute("aria-label", "Look at it");
        crop.onclick = () => wholePicture(img, crop);
        crop.appendChild(img);
        return crop;
      }
      const crop = framed(preview, img);
      // `lines` are the boxes of the passage, one for each line of the picture it runs over.
      function point(lines, origin) {
        const size = { width: img.naturalWidth, height: img.naturalHeight };
        const letters = lines.map(box => lettersIn(img, box));
        // They are all of one size. The longest line shows best how high they are.
        const { tall } = letters.reduce((a, b) => b.width > a.width ? b : a);
        const motion = matchMedia("(prefers-reduced-motion: reduce)");
        const frames = [];
        let from = origin, arrived = false, width = 0;

        // One part of the picture as it looks at this width: where it is cut, a line under each of
        // its rows of words and, in the first part, the eye. Nothing is drawn yet.
        function look(rows, first, most, rem, room, high) {
          const left = Math.min(...rows.map(({ box }) => box[0])), top = Math.min(...rows.map(({ box }) => box[1]));
          const all = [left, top, Math.max(...rows.map(({ box }) => box[0] + box[2])) - left, Math.max(...rows.map(({ box }) => box[1] + box[3])) - top];
          for (const side of [0, 4.75 * rem]) {
            const width = Math.round(section.clientWidth - side);
            const at = cropFor(all, size, width, rem, most, side ? Math.min(room, 1.5) : room, high), height = Math.round(at.height);
            const canvas = document.createElement("canvas");
            canvas.width = width;
            canvas.height = height;
            const pen = canvas.getContext("2d", { willReadFrequently: true });
            const whole = { width: size.width * at.zoom, height: size.height * at.zoom };
            pen.drawImage(img, -at.left, -at.top, whole.width, whole.height);
            const busy = inked(pen.getImageData(0, 0, width, height).data, width, height);
            const marks = visible(rows, at, whole, width, height);
            const lines = marks.map(({ box: [x, y, w, h], base }) => underline({ left: x * whole.width - at.left, right: (x + w) * whole.width - at.left,
              top: y * whole.height - at.top, bottom: (y + h) * whole.height - at.top,
              base: (y + h * base) * whole.height - at.top, tall: tall * at.zoom }, busy, height));
            const drawn = over(lines.slice(0, -1));
            const place = onPicture(lines.at(-1), { left: 0, top: 0, right: width, bottom: height }, (...box) => busy(...box) || drawn(...box), rem / 16);
            const inside = !first || place.left >= 0 && place.left + place.width <= width;
            if (inside || side) return { at, width, height, whole, pen, marks, lines, place, tip: inside ? "" : place.tip, letters: tall * at.zoom };
          }
        }

        // Where a passage of several lines is shown in parts, a part also marks what it shows of
        // the other lines. The line it was cut for comes last: the eye belongs to that one.
        function visible(rows, at, whole, width, height) {
          if (lines.length < 2 || rows.length > 1) return rows;
          const from = at.left / whole.width, to = (at.left + width) / whole.width;
          const all = lines.map(([x, y, w, h], i) => ({ line: i, base: letters[i].base, box: [Math.max(x, from), y, Math.min(x + w, to) - Math.max(x, from), h] }));
          return all.filter(({ line, box: [, y, w, h] }) => line === rows[0].line ||
            w * whole.width > tall * at.zoom && y * whole.height >= at.top && (y + h) * whole.height <= at.top + height)
            .sort((a, b) => (a.line === rows[0].line) - (b.line === rows[0].line));
        }

        // The whole passage in one part while its words stay readable there. Where it is too wide for
        // that, line by line, each line in as many parts as it takes and all at one size.
        function looks(rem) {
          const rows = lines.map((box, i) => ({ box, line: i, base: letters[i].base }));
          if (rows.length > 1) {
            const one = look(rows, true, tall, rem, 1);
            if (one.letters >= .75 * rem) return [one];
          }
          const room = Math.max(1, section.clientWidth - 5.5 * rem);
          const cut = rows.flatMap(({ box, line, base }, i) => {
            const count = Math.ceil(box[2] * size.width * .875 * rem / tall / room);
            return parts(box, { ...letters[i], tall }, Math.max(1, count)).map(box => ({ box, line, base }));
          });
          const most = Math.max(tall, ...cut.map(({ box }) => box[2] * size.width * rem / room));
          if (rows.length < 2) return cut.map((row, i) => look([row], !i, most, rem, 5.5));
          const shown = [];
          for (const row of cut) {
            const [x, , w] = row.box;
            if (shown.some(({ marks }) => marks.some(({ line, box }) => line === row.line && box[0] <= x + 1e-6 && box[0] + box[2] >= x + w - 1e-6))) continue;
            shown.push(look([row], !shown.length, most, rem, 5.5, shown.length ? 6 : 12));
          }
          return shown;
        }

        function add() {
          if (!frames.length) return frames.push({ preview, crop, shown: img, unders: [] });
          const more = document.createElement("div"), shown = img.cloneNode();
          more.className = "vision-copy-frame";
          shown.removeAttribute("style");
          frames.at(-1).preview.after(more);
          frames.push({ preview: more, crop: framed(more, shown), shown, unders: [] });
        }

        function paint({ preview, crop, shown, unders }, { at, width, height, whole, pen, lines, tip }) {
          preview.dataset.tip = tip;
          Object.assign(crop.style, { width: width + "px", height: height + "px" });
          Object.assign(shown.style, { width: whole.width + "px", height: whole.height + "px", left: -at.left + "px", top: -at.top + "px" });
          while (unders.length > lines.length) unders.pop().remove();
          while (unders.length < lines.length) {
            unders.push(node(preview, "vision-copy-line"));
            crop.after(unders.at(-1)); // below the eye
          }
          lines.forEach((line, i) => {
            const under = unders[i];
            move(under, line.left, line.top);
            // With no room for its white edge the line takes the gold that stands out here.
            const [r, g, b] = pen.getImageData(Math.max(0, Math.round(line.left)), Math.max(0, Math.round(line.top)), 1, 1).data;
            const gold = line.bare && r * .3 + g * .6 + b * .1 < 128 ? "#e0b54c" : "#78580d";
            under.classList.toggle("bare", line.bare);
            const stop = (color, at) => color + " " + at + "px";
            const stops = line.parts.flatMap(([a, z]) => [stop("transparent", a), stop(gold, a), stop(gold, z), stop("transparent", z)]);
            Object.assign(under.style, { width: line.width + "px", height: line.height + "px", background: "linear-gradient(90deg," + stops + ")" });
          });
        }

        // Every width is drawn afresh, so the passage looks the same whether the conversation
        // had this width from the start or got it when a panel opened.
        const join = node(preview, "vision-copy-join"), eye = node(preview, "vision-tip");
        join.hidden = true;
        function lay() {
          width = section.clientWidth;
          if (width < 1) return;
          const rem = parseFloat(getComputedStyle(document.documentElement).fontSize), now = looks(rem);
          while (frames.length > now.length) frames.pop().preview.remove();
          while (frames.length < now.length) add();
          now.forEach((part, i) => paint(frames[i], part));
          const { place, lines } = now[0];
          join.style.height = lines.at(-1).height + "px";
          if (!arrived) {
            seen.disconnect();
            return seen.observe(frames[0].unders.at(-1));
          }
          const host = preview.getBoundingClientRect();
          draw(eye, { ...place, left: place.left + host.left, top: place.top + host.top }, from, motion.matches);
          from = null;
          move(eye, place.left, place.top);
          join.hidden = !place.leader;
          if (place.leader) connect(join, place);
        }
        const seen = new IntersectionObserver(entries => {
          if (arrived || !entries.some(e => e.intersectionRatio >= .99)) return;
          seen.disconnect();
          arrived = true;
          lay();
        }, { threshold: .99 });
        lay();
        new ResizeObserver(() => { if (section.clientWidth !== width) lay(); }).observe(section);
      }
      if (boxes.length === 1) return point(boxes[0], heading.getBoundingClientRect());
      const rings = boxes.flatMap((lines, i) => lines.map(([x, y, w, h], line) => {
        const ring = node(preview, "vision-copy-target", "div", line ? "" : String(i + 1));
        Object.assign(ring.style, { left: x * 100 + "%", top: y * 100 + "%", width: w * 100 + "%", height: h * 100 + "%" });
        return ring;
      }));
      message.textContent = "Two places match. Which one did you mean?";
      boxes.forEach((box, i) => {
        const choose = node(message, "vision-show", "button", String(i + 1));
        choose.type = "button";
        choose.onclick = () => {
          const origin = choose.getBoundingClientRect();
          message.replaceChildren();
          for (const ring of rings) ring.remove();
          point(box, origin);
        };
      });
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
    // Everything the person asked about is marked, not only the last of it.
    if (spec.panel === "capture") {
      return capture(lane, stream.map(item => item.kind === "activity" && item.showControl).filter(c => c?.panel === "capture"), user);
    }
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

  window.RichVisionGuide = { find, position, place, cropFor, lettersIn, underline, parts, onPicture, reveal, offered, offer, draw, controlName, visibleBottom, restore };
})();
