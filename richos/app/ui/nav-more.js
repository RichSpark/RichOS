"use strict";
// THE THREE DOTS on the navigation rail, the menu beside them and "Customize sidebar" (design rounds
// 177, 177.1 and 177.2; the CEO's pick, 2027-01-01).
//
// The user has up to seven tools on the bar, in the order he wants. Every other tool is under the
// dots. His choice is saved with the app's other settings (`set_sidebar_tools`, richos-core
// `config.rs`), so it is the same after a restart, after an update and in every company.
//
// The rail's own buttons (index.html) stay the only doors: an item in the menu presses its rail
// button, which is kept in the rail but not shown (`.nr-under`). So what a tool opens is written once.
//
// A TOOL THE APP DOES NOT OFFER ON THIS MAC has `hidden` on its rail button (the pages set it). Such
// a tool is neither on the bar nor in the menu nor in the list, and keeps its place in the order. When
// it comes back it is on the bar again where it was. If its place was filled meanwhile it waits under
// the dots (`waits`) and takes its place back as soon as one is free.
(function () {
  const nav = document.getElementById("nav-rail");
  const more = document.getElementById("nr-more");
  const rail = window.RichNavRail;
  if (!nav || !more || !rail) return;
  const MAX = 7;
  // The order the bar starts with: true = on the bar, false = under the dots. RichFinder is under the
  // dots because the sidebar has Search (RichFinder) (round 177.2).
  const DEFAULT = [["meet", true], ["richdesktop", true], ["richfiles", true], ["glance", true], ["cleaner", true],
    ["scribe", true], ["brief", true], ["place", false], ["vision", false], ["pass", false], ["finder", false], ["export", false]];
  const NAME = { meet: "RichMeet", richdesktop: "RichDesktop", richfiles: "RichFiles", glance: "RichGlance", cleaner: "RichCleaner",
    scribe: "RichScribe", brief: "RichBrief", place: "RichPlace", vision: "RichVision", pass: "RichPass", finder: "RichFinder",
    export: "RichExport GPT Exporter" };
  const svg = (inner) => `<svg viewBox="0 0 20 20" class="nr-glyph" aria-hidden="true" focusable="false">${inner}</svg>`;
  const SLIDERS = svg('<g fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M2.5 6.2h7.6M15.4 6.2h2.1M2.5 13.8h2.1M9.9 13.8h7.6"/><circle cx="12.7" cy="6.2" r="2.5"/><circle cx="7.2" cy="13.8" r="2.5"/></g>');
  const CHECK = '<svg viewBox="0 0 20 20" aria-hidden="true" focusable="false"><path d="m5.6 10.4 3 3 5.8-6.4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  const GRIP = svg('<g fill="currentColor"><circle cx="7.4" cy="4.6" r="1.35"/><circle cx="12.6" cy="4.6" r="1.35"/><circle cx="7.4" cy="10" r="1.35"/><circle cx="12.6" cy="10" r="1.35"/><circle cx="7.4" cy="15.4" r="1.35"/><circle cx="12.6" cy="15.4" r="1.35"/></g>');

  const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches;
  const el = (tag, cls, html) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (html != null) n.innerHTML = html;
    return n;
  };
  const buttons = new Map(DEFAULT.map(([k]) => [k, document.getElementById("nr-" + k)]));
  const railBtn = (k) => buttons.get(k);
  const offered = (t) => !railBtn(t.k).hidden;
  /// Its gold dot is on: it needs the user.
  const dotOn = (k) => !!railBtn(k).querySelector(".nr-dot:not([hidden])");

  // ---- the order ---------------------------------------------------------------------------------
  const fresh = () => DEFAULT.map(([k, on]) => ({ k, on }));
  let order = fresh();
  /// Chosen and with a place on the bar. A chosen tool without one waits under the dots.
  const placed = (t) => t.on && !t.waits;
  const onBar = (o = order) => o.filter((t) => placed(t) && offered(t));
  const under = (o = order) => o.filter((t) => !placed(t) && offered(t));
  /// A tool that waits takes its place as soon as one is free. True when one did.
  function settle() {
    let taken = false;
    for (const t of order) {
      if (!t.waits || !offered(t) || order.filter(placed).length >= MAX) continue;
      t.waits = false;
      taken = true;
    }
    return taken;
  }

  /// The saved choice, with every tool this build has. One added since goes under the dots, after
  /// the tool it follows in `DEFAULT`. One a later build added and this one does not know stays in
  /// the file as it is (`unknown`).
  let unknown = [];
  function read(saved) {
    if (!Array.isArray(saved) || !saved.length) return fresh();
    const seen = new Set(), out = [];
    let on = 0;
    unknown = saved.filter((t) => !NAME[t.id]);
    for (const t of saved) {
      if (!NAME[t.id] || seen.has(t.id)) continue;
      seen.add(t.id);
      const waits = t.on === true && (t.waits === true || ++on > MAX);
      out.push({ k: t.id, on: t.on === true, waits });
    }
    DEFAULT.forEach(([k], i) => {
      if (seen.has(k)) return;
      const before = i ? out.findIndex((t) => t.k === DEFAULT[i - 1][0]) : -1;
      out.splice(before + 1, 0, { k, on: false });
    });
    return out;
  }
  // One save at a time, in the order the changes were made.
  let saving = Promise.resolve();
  function save() {
    const tools = order.map((t) => ({ id: t.k, on: t.on, ...(t.waits && { waits: true }) })).concat(unknown);
    saving = saving.then(() => window.RichBridge.invoke("set_sidebar_tools", { tools }))
      .catch((e) => window.RichSettings?.toast?.(String(e)));
  }

  /// Puts the bar in `o`'s order. What stays slides to its place, what arrives grows in.
  function lay(o = order, still) {
    const shown = () => [...nav.querySelectorAll(".nr-group:not(.nr-bottom) > .nr-item")].filter((b) => b.getClientRects().length);
    const was = still || reduced() ? null : new Map(shown().map((b) => [b, b.getBoundingClientRect().top]));
    const want = o.map((t) => railBtn(t.k));
    o.forEach((t, i) => want[i].classList.toggle("nr-under", !placed(t)));
    // Moved only when the order is another one: a button that moves while it is pressed loses the press.
    const now = [...more.parentNode.children].filter((b) => want.includes(b));
    if (want.some((b, i) => b !== now[i])) more.before(...want);
    const needs = under(o).some((t) => dotOn(t.k));
    more.querySelector(".nr-dot").hidden = !needs;
    more.setAttribute("aria-label", needs ? "More, a tool in here needs you" : "More");
    rail.paint();
    if (!was) return;
    for (const b of shown()) {
      const before = was.get(b), now = b.getBoundingClientRect().top;
      if (before == null) b.animate([{ opacity: 0, transform: "scale(.5)" }, { opacity: 1, transform: "scale(1.12)", offset: 0.65 }, { opacity: 1, transform: "none" }], { duration: 300, easing: "ease-out" });
      else if (Math.abs(before - now) > 0.5) b.animate([{ transform: `translateY(${before - now}px)` }, { transform: "none" }], { duration: 240, easing: "cubic-bezier(.25,1,.4,1)" });
    }
  }

  // ---- the menu ----------------------------------------------------------------------------------
  const menu = el("div", "menu nr-menu");
  menu.id = "nr-menu";
  menu.hidden = true;
  menu.setAttribute("role", "menu");
  menu.setAttribute("aria-label", "More");
  menu.dataset.dismiss = "escape";
  document.body.append(menu);
  const items = () => [...menu.querySelectorAll(".nr-menu-item")];
  let pinned = false, leaving = 0;

  function fill() {
    const now = rail.selected;
    const list = under().map((t) => {
      const b = railBtn(t.k), i = el("button", "nr-menu-item");
      i.dataset.k = t.k;
      i.append(b.querySelector(".nr-glyph").cloneNode(true), el("span", "nr-menu-name", NAME[t.k]));
      if (dotOn(t.k)) {
        i.append(el("span", "nr-menu-dot"));
        i.setAttribute("aria-label", b.getAttribute("aria-label"));
      }
      if (now === t.k) {
        i.classList.add("is-sel");
        i.setAttribute("aria-current", "page");
      }
      return i;
    });
    const customize = el("button", "nr-menu-item", SLIDERS + '<span class="nr-menu-name">Customize sidebar</span>');
    customize.dataset.k = "customize";
    for (const i of [...list, customize]) {
      i.type = "button";
      i.tabIndex = -1;
      i.setAttribute("role", "menuitem");
    }
    const line = el("div", "nr-menu-sep");
    line.setAttribute("role", "separator");
    menu.replaceChildren(...list, ...(list.length ? [line] : []), customize);
  }
  /// The first item stands level with the dots and the menu starts where the dots end, so the pointer
  /// goes straight across. Near the window's bottom the menu moves up only as far as it must.
  function place() {
    const b = more.getBoundingClientRect();
    menu.style.left = Math.round(b.right + 4) + "px";
    const first = menu.querySelector(".nr-menu-item");
    const top = b.top + b.height / 2 - first.offsetHeight / 2 - first.offsetTop - menu.clientTop;
    menu.style.top = Math.round(Math.max(8, Math.min(top, innerHeight - menu.offsetHeight - 8))) + "px";
  }
  function open(pin) {
    clearTimeout(leaving);
    if (pin) pinned = true;
    if (!menu.hidden || !card.hidden) return;
    fill();
    menu.hidden = false;
    place();
    more.setAttribute("aria-expanded", "true");
  }
  function close(focus) {
    clearTimeout(leaving);
    pinned = false;
    if (menu.hidden) return;
    menu.hidden = true;
    more.setAttribute("aria-expanded", "false");
    if (focus) more.focus();
  }
  const leave = () => {
    clearTimeout(leaving);
    if (!pinned) leaving = setTimeout(close, 280);
  };
  for (const n of [more, menu]) {
    n.addEventListener("pointerenter", (e) => { if (e.pointerType !== "touch") open(false); });
    n.addEventListener("pointerleave", (e) => { if (e.pointerType !== "touch") leave(); });
  }
  // Another icon on the bar has its own name to show there.
  nav.addEventListener("pointerover", (e) => {
    const b = e.target.closest(".nr-item, .nr-res");
    if (b && b !== more) close();
  });
  more.addEventListener("click", (e) => {
    // The dots open nothing themselves, so nothing on screen steps aside for them (nav-rail.js).
    e.stopPropagation();
    if (!card.hidden) return shut(true);
    if (pinned) return close();
    open(true);
    if (e.detail === 0) items()[0].focus();
  });
  more.addEventListener("keydown", (e) => {
    if (e.key !== "ArrowRight" || !card.hidden) return;
    e.preventDefault();
    open(true);
    items()[0].focus();
  });
  menu.addEventListener("click", (e) => {
    const i = e.target.closest(".nr-menu-item");
    if (!i) return;
    const byKey = e.detail === 0;
    // By the keyboard, what the tool opens hands the focus back to the dots when it closes.
    close(byKey);
    if (i.dataset.k !== "customize") return void railBtn(i.dataset.k).click();
    // A sheet open over the app steps aside first, as for a place on the rail (nav-rail.js).
    const closed = rail.stepAside();
    if (closed === null) return;
    window.RichosMonitor?.closeSheet?.();
    if (closed) setTimeout(customize, 0, byKey);
    else customize(byKey);
  });
  menu.addEventListener("pointermove", (e) => {
    const i = e.target.closest(".nr-menu-item");
    if (i && menu.contains(document.activeElement) && document.activeElement !== i) i.focus({ preventScroll: true });
  });
  menu.addEventListener("keydown", (e) => {
    const all = items(), at = all.indexOf(document.activeElement);
    const to = { ArrowDown: at + 1, ArrowUp: at - 1 + all.length, Home: 0, End: all.length - 1 }[e.key];
    if (to != null) {
      e.preventDefault();
      all[to % all.length].focus();
    } else if (e.key === "ArrowLeft") {
      e.preventDefault();
      close(true);
    } else if (e.key === "Tab") close();
  });

  // ---- Customize sidebar ---------------------------------------------------------------------------
  const scrim = el("div", "nr-scrim");
  scrim.id = "nr-scrim";
  scrim.hidden = true;
  document.getElementById("app").append(scrim);
  const card = el("section", "nr-card", `<header><h2 id="nr-card-t">Customize sidebar</h2><button type="button" class="nr-done" id="nr-done">Done</button></header>
    <p class="nr-say"><span class="nr-say-line" role="status"></span><span class="nr-count"></span></p><ul class="nr-list"></ul>`);
  card.id = "nr-card";
  card.hidden = true;
  card.setAttribute("role", "dialog");
  card.setAttribute("aria-labelledby", "nr-card-t");
  card.dataset.dismiss = "control:#nr-done";
  document.body.append(card);
  const list = card.querySelector(".nr-list"), line = card.querySelector(".nr-say-line"), count = card.querySelector(".nr-count");
  const rows = new Map();
  /// The tools in the list, in order: the ones this Mac has.
  const listed = (o = order) => o.filter(offered);

  function say(full) {
    count.textContent = `${onBar().length} of ${MAX}`;
    line.textContent = full ? "Uncheck one first." : `Choose up to ${MAX}. Drag to rearrange.`;
    card.classList.toggle("is-full", !!full);
  }
  function build() {
    rows.clear();
    for (const t of listed()) {
      const li = el("li", "nr-row");
      li.dataset.k = t.k;
      const pick = el("button", "nr-pick");
      pick.type = "button";
      pick.setAttribute("role", "checkbox");
      pick.setAttribute("aria-checked", String(placed(t)));
      pick.append(el("span", "nr-check", CHECK), railBtn(t.k).querySelector(".nr-glyph").cloneNode(true), el("span", "nr-row-name", NAME[t.k]));
      const grip = el("button", "nr-grip", GRIP);
      grip.type = "button";
      grip.setAttribute("aria-label", `Move ${NAME[t.k]}, arrow keys`);
      li.append(pick, grip);
      rows.set(t.k, li);
    }
    list.replaceChildren(...rows.values());
  }
  function customize(byKey) {
    build();
    say();
    card.hidden = false;
    scrim.hidden = false;
    document.body.classList.add("nr-customizing");
    seat();
    (byKey ? list.querySelector(".nr-pick") : card.querySelector(".nr-done")).focus({ preventScroll: true, focusVisible: !!byKey });
  }
  /// A row stands level with its icon on the bar.
  function seat() {
    const first = onBar()[0];
    const level = (first ? railBtn(first.k) : more).getBoundingClientRect(), row = first ? rows.get(first.k) : list.firstChild;
    card.style.left = Math.round(nav.getBoundingClientRect().right + 8) + "px";
    const top = level.top + level.height / 2 - (row.offsetTop + row.offsetHeight / 2);
    card.style.top = Math.round(Math.max(8, Math.min(top, innerHeight - card.offsetHeight - 8))) + "px";
  }
  function shut(focus) {
    if (card.hidden) return;
    endDrag?.();
    card.hidden = true;
    scrim.hidden = true;
    document.body.classList.remove("nr-customizing");
    if (focus) more.focus({ preventScroll: true, focusVisible: false });
  }
  card.querySelector(".nr-done").addEventListener("click", () => shut(true));
  scrim.addEventListener("click", () => shut(true));
  nav.addEventListener("click", (e) => {
    const b = e.target.closest(".nr-item");
    if (b && b !== more) {
      shut();
      close();
    }
  }, true);

  let dragged = false;
  list.addEventListener("click", (e) => {
    const p = e.target.closest(".nr-pick");
    if (!p || dragged) return;
    const li = p.parentNode, t = order.find((x) => x.k === li.dataset.k);
    if (!placed(t) && onBar().length >= MAX) {
      say(true);
      if (!reduced()) li.animate([0, -5, 5, -3, 3, 0].map((x) => ({ transform: `translateX(${x}px)` })), { duration: 280 });
      return;
    }
    t.on = !placed(t);
    t.waits = false;
    // The place may be one kept for a tool this Mac does not have right now. That tool then waits.
    const all = order.filter(placed);
    if (all.length > MAX) all.filter((x) => !offered(x)).pop().waits = true;
    settle();
    for (const x of listed()) rows.get(x.k).querySelector(".nr-pick").setAttribute("aria-checked", String(placed(x)));
    say();
    lay();
    save();
  });

  /// `order` with the tool at place `from` of the list moved to place `to` of it. A tool that is not
  /// in the list stays behind the one it stands behind.
  function moved(from, to, seen = listed()) {
    const k = seen[from], next = order.filter((t) => t !== k);
    const beside = seen[to], at = next.indexOf(beside) + (to > from ? 1 : 0);
    next.splice(at, 0, k);
    return next;
  }
  /// Moves tool k to place `to` in the list, for the arrow keys.
  function move(k, to) {
    const from = listed().findIndex((t) => t.k === k);
    if (to < 0 || to >= rows.size || to === from) return;
    const was = new Map([...rows.values()].map((r) => [r, r.offsetTop]));
    order = moved(from, to);
    list.append(...listed().map((t) => rows.get(t.k)));
    if (!reduced()) for (const [r, top] of was) if (r.offsetTop !== top) r.animate([{ transform: `translateY(${top - r.offsetTop}px)` }, { transform: "none" }], { duration: 180, easing: "ease-out" });
    lay();
    save();
    line.textContent = `${NAME[k]}: ${to + 1} of ${rows.size}`;
  }
  list.addEventListener("keydown", (e) => {
    const step = { ArrowUp: -1, ArrowDown: 1 }[e.key];
    if (!step) return;
    e.preventDefault();
    const g = e.target.closest(".nr-grip");
    if (g) {
      const k = g.parentNode.dataset.k;
      move(k, listed().findIndex((t) => t.k === k) + step);
      g.focus();
    } else {
      const all = [...list.querySelectorAll(".nr-pick")], at = all.indexOf(e.target.closest(".nr-pick"));
      all[(at + step + all.length) % all.length]?.focus();
    }
  });

  // Dragging: the row follows the pointer, the others make room and the bar beside it already shows
  // the result.
  let endDrag = null;
  list.addEventListener("pointerdown", (e) => {
    const li = e.target.closest(".nr-row");
    if (!li || e.button || endDrag) return;
    dragged = false;
    const seen = listed(), y0 = e.clientY, scroll0 = list.scrollTop, pitch = li.offsetHeight;
    const from = seen.findIndex((t) => t.k === li.dataset.k);
    let to = from, next = order, live = false;
    const drag = (ev) => {
      if (!live) {
        if (Math.abs(ev.clientY - y0) < 4) return;
        live = dragged = true;
        li.classList.add("is-lifted");
        card.classList.add("is-dragging");
        list.setPointerCapture(e.pointerId);
      }
      const box = list.getBoundingClientRect();
      if (ev.clientY < box.top + 20) list.scrollTop -= 8;
      else if (ev.clientY > box.bottom - 20) list.scrollTop += 8;
      const dy = Math.max(-from * pitch - 6, Math.min((seen.length - 1 - from) * pitch + 6, ev.clientY - y0 + list.scrollTop - scroll0));
      li.style.transform = `translateY(${dy}px)`;
      const at = Math.max(0, Math.min(seen.length - 1, from + Math.round(dy / pitch)));
      if (at === to) return;
      to = at;
      next = to === from ? order : moved(from, to, seen);
      const places = next.filter((t) => seen.includes(t));
      seen.forEach((t, i) => { if (i !== from) rows.get(t.k).style.transform = `translateY(${(places.indexOf(t) - i) * pitch}px)`; });
      lay(next);
    };
    const land = () => {
      order = next;
      card.classList.remove("is-dragging");
      li.classList.remove("is-lifted", "is-landing");
      for (const r of rows.values()) {
        r.style.transition = "none";
        r.style.transform = "";
      }
      list.append(...order.filter((t) => seen.includes(t)).map((t) => rows.get(t.k)));
      void list.offsetWidth;
      for (const r of rows.values()) r.style.transition = "";
      dragged = false;
      endDrag = null;
      say();
      if (to !== from) save();
      if (late) refresh();
    };
    const drop = () => {
      removeEventListener("pointermove", drag);
      removeEventListener("pointerup", drop);
      removeEventListener("pointercancel", drop);
      if (!live) {
        endDrag = null;
        if (late) setTimeout(refresh); // after the press this was
        return;
      }
      li.classList.add("is-landing");
      li.style.transform = `translateY(${(to - from) * pitch}px)`;
      const timer = setTimeout(land, reduced() ? 0 : 150);
      // Closed while the row lands: it lands at once.
      endDrag = () => { clearTimeout(timer); land(); };
    };
    endDrag = () => { drop(); endDrag?.(); };
    addEventListener("pointermove", drag);
    addEventListener("pointerup", drop);
    addEventListener("pointercancel", drop);
  });

  addEventListener("pointerdown", (e) => { if (!menu.contains(e.target) && !more.contains(e.target)) close(); }, true);
  // Also sent by the app itself when something on the rail changes its size (swearmeter.js).
  addEventListener("resize", () => {
    if (!menu.hidden) place();
    if (!card.hidden) seat();
  });

  // A tool that comes or goes, and a dot that comes or goes on a tool under the dots. A dot is often
  // set to what it already is, and then nothing here is drawn again.
  const here = () => DEFAULT.filter(([k]) => !railBtn(k).hidden).map(([k]) => k).join();
  const needy = () => DEFAULT.filter(([k]) => dotOn(k)).map(([k]) => k).join();
  /// A tool came or went while a row was held: the bar and the list take it in once the row has landed.
  let late = false;
  function refresh() {
    late = false;
    if (settle()) save();
    lay(order, true);
    if (!menu.hidden) fill();
    if (card.hidden) return;
    build();
    say();
  }
  let tools = here(), dots = needy();
  new MutationObserver(() => {
    const came = tools !== here();
    if (!came && dots === needy()) return;
    tools = here();
    dots = needy();
    if (endDrag) late = true;
    else if (came) refresh();
    else {
      lay(order, true);
      if (!menu.hidden) fill();
    }
  }).observe(nav, { subtree: true, attributes: true, attributeFilter: ["hidden"] });

  window.RichNavMore = {
    /// Which rail item stands for tool k: itself or the dots that hold it.
    seat: (k) => (under().some((t) => t.k === k) ? "more" : k),
    close,
    /// What opens over the app opens in front: the menu and the card step aside for it.
    stepAside() {
      close();
      shut();
    },
  };
  lay(order, true);
  Promise.resolve(window.RichBridge?.invoke("get_sidebar_tools", {})).then((saved) => {
    order = read(saved);
    settle();
    lay(order, true);
  }, () => {});
})();
