"use strict";
// THE NAVIGATION RAIL (design round 58, version A "Hairline"; the CEO's pick, 2026-11-06).
//
// His words: "The Codex desktop app has this navigation rail with icons. I think the RichOS app
// also needs such navigation rail for quick access to some things or areas." The items and what
// each opens are Urban's (richos-hq `docs/design/2026-11-06-navigation-rail-recommendation.md`),
// and NOTHING IS REBUILT: every item opens the surface that already exists.
//
//   Home         the home screen (`RichHome.show`), the same door as the RichOS wordmark. The
//                rail is not on the home screen: it lives in `#app`, which the home screen
//                covers and makes inert.
//   Chats        the app itself: companies, chats, the conversation. Selected while nothing
//                else on the rail is.
//   THE TOOLS    the user chooses up to seven for the rail and their order; the others are under the
//                three dots (`nav-more.js`, rounds 177 to 177.2). What each opens is here either way,
//                and a tool under the dots selects the dots.
//   RichFinder   the search palette ⌘K opens (`RichSearch.open`). Selected while it is open.
//   RichCleaner  RichCleaner's own window (`cleaner_open_window`), in front. Never selected: it
//                is another window. A gold dot while RichCleaner is on and needs the user (round 145).
//   RichScribe   the RichScribe sheet Settings opens (`RichDictation.open`), with a gold dot
//                while a Mac permission is missing. Shown only where RichScribe is (the app says
//                so); selected while the sheet is open.
//   Bust a bug   the Bust a bug panel Settings opens, over the screen you are on; inert while a
//                report is open, exactly as the Settings row is. Selected while the panel is open.
//   resources    the live square (`resources.js` mounts it in `#nr-res`). Never selected.
//   your name    Settings, on the name field while no name is set (`main.js` paints it). Never
//                selected.
//
// Selected = the glyph in gold, a soft gold tile behind it and a 3 px gold bar at the rail's left
// edge that slides to it: the bar is a shape, so the state never rests on color alone. Every item
// is a button with its name for a screen reader, the selected one is `aria-current="page"`, a
// tooltip with its name (and shortcut) shows to its right on hover and keyboard focus, and the
// arrow keys move up and down the rail.
(function () {
  const nav = document.getElementById("nav-rail");
  if (!nav) return;
  const tip = document.getElementById("nr-tip");
  const ind = nav.querySelector(".nr-ind");
  const item = (k) => document.getElementById("nr-" + k);
  const reduced = () => window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  // ---- pages ------------------------------------------------------------------------------------
  // A page is a place on the rail that replaces the conversation in the main area. Chats is the
  // app as it always was; a feature that brings its own page registers it (`registerPage`).
  const pages = new Map();
  let page = "chats";
  function showPage(name) {
    if (name !== "chats" && !pages.has(name)) return;
    if (name === page) return paint();
    const was = pages.get(page);
    page = name;
    if (was && was.hide) was.hide();
    const now = pages.get(page);
    if (now && now.show) now.show();
    document.body.dataset.page = page;
    paint();
    // Going to a page is his own navigation: the shell closes a company question it answers.
    window.dispatchEvent(new CustomEvent("richos:rail-page", { detail: page }));
  }

  // ---- what each item opens --------------------------------------------------------------------
  function bugBusy() {
    const s = window.RichSettings;
    return !!(s && s.bugBusy && s.bugBusy());
  }
  const OPEN = {
    home() {
      showPage("chats");
      if (window.RichHome && window.RichHome.show) window.RichHome.show("nav-rail");
    },
    chats() {
      showPage("chats");
    },
    finder() {
      if (window.RichSearch) window.RichSearch.open();
    },
    cleaner() {
      if (window.RichCleaner && window.RichCleaner.library) {
        Promise.resolve(window.RichCleaner.library()).catch((e) => {
          if (window.RichSettings && window.RichSettings.toast) window.RichSettings.toast(String(e));
        });
      }
    },
    scribe() {
      if (window.RichDictation) window.RichDictation.open();
    },
    bug() {
      if (bugBusy()) return;
      if (window.RichSettings && window.RichSettings.bustABug) window.RichSettings.bustABug();
    },
    me() {
      if (!window.RichSettings) return;
      if (item("me").classList.contains("is-unset")) {
        window.RichSettings.openMenu({ focus: "#user-name-input", call: true });
      } else {
        window.RichSettings.openMenu();
      }
    },
  };

  /// A press on the rail goes where the item goes, so a sheet or palette open in the content area
  /// steps aside first, each by its own declared way out (`RichDismiss.dismiss`: the control a
  /// `control:` declaration names, or the surface's own close for an `escape` one: the palette,
  /// Corrections, Feedback). The Bust a bug panel stays (it is beside the screen, not over it,
  /// and holds a report), and so does Settings, which closes on any press outside itself.
  /// Returns null while a first-run question owns the window (the rail then does nothing), else
  /// how many surfaces it closed.
  function clearForRail(item) {
    const D = window.RichDismiss;
    if (D && D.question && D.question()) return null;
    // Bust a bug reports the screen as it is, Settings opens over anything, and RichCleaner is
    // another window: none of them is a place, so nothing steps aside for them.
    if (item === "bug" || item === "me" || item === "cleaner") return 0;
    const keep = (o) => (item === "finder" && o.id === "search-overlay") || (item === "scribe" && o.id === "dictation-sheet");
    // Topmost first, one at a time, as Escape would: a surface refuses to close while another
    // covers it, so stacked sheets (the palette under RichScribe) close from the top down.
    const open = () => {
      const all = D && D.open ? D.open() : Array.from(document.querySelectorAll(".overlay:not([hidden])"));
      return all.filter((o) => o.classList.contains("overlay") && !o.hidden && !keep(o));
    };
    let closed = 0;
    // Token spend is a screen of its own, not an `.overlay`, and the rail stays on it: a place or a
    // tool steps it aside by `RichSpend.leave` (Home, if it was beneath, is not brought back).
    if (document.body.classList.contains("spend-open") && window.RichSpend) { window.RichSpend.leave(); closed++; }
    for (let tries = 0; tries < 12; tries++) {
      const top = open()[0];
      if (!top) break;
      if (D && D.dismiss) D.dismiss(top);
      else top.hidden = true;
      if (!top.hidden) break;
      closed++;
    }
    return closed;
  }

  nav.addEventListener("click", (e) => {
    const b = e.target.closest ? e.target.closest(".nr-item[data-item]") : null;
    if (!b || !nav.contains(b)) return;
    hideTip();
    if (b.getAttribute("aria-disabled") === "true") return;
    // Opening the standalone app leaves the current RichOS surface in place.
    if (b.dataset.item === "richfiles" && window.RichFilesPage?.opensStandalone()) {
      window.RichFilesPage.open();
      return;
    }
    const closed = clearForRail(b.dataset.item);
    if (closed === null) return;
    const go = OPEN[b.dataset.item] || (pages.has(b.dataset.item) ? () => showPage(b.dataset.item) : null);
    if (!go) return;
    // A closed surface may still hand focus back to its opener a moment later (the RichScribe
    // sheet's close returns it to Settings in a microtask). The destination opens after that,
    // so the keyboard lands where the press went.
    if (closed) setTimeout(go, 0);
    else go();
  });

  // ---- what is selected -------------------------------------------------------------------------
  const isUp = (id) => {
    const n = document.getElementById(id);
    return !!(n && !n.hidden && n.isConnected);
  };
  function selected() {
    if (isUp("bugdock")) return "bug";
    if (isUp("search-overlay")) return "finder";
    if (isUp("dictation-sheet")) return "scribe";
    return page;
  }

  let laidOut = false;
  function paint() {
    const open = selected();
    const sel = window.RichNavMore ? window.RichNavMore.seat(open) : open;
    for (const b of nav.querySelectorAll(".nr-item[data-item]")) {
      const on = b.dataset.item === sel;
      b.classList.toggle("is-sel", on);
      if (on) b.setAttribute("aria-current", "page");
      else b.removeAttribute("aria-current");
    }
    const bug = item("bug");
    if (bug) {
      if (bugBusy()) bug.setAttribute("aria-disabled", "true");
      else bug.removeAttribute("aria-disabled");
    }
    moveIndicator(sel);
  }

  function moveIndicator(sel) {
    const b = sel ? nav.querySelector('.nr-item[data-item="' + sel + '"]') : null;
    if (!b || b.hidden || !b.getClientRects().length) {
      ind.classList.remove("is-on");
      return;
    }
    // Where the item stands when it has come to rest: an item that is sliding to a new place
    // (`nav-more.js`) is not there yet, and the bar goes with it.
    const y = Math.round(b.offsetTop + (b.offsetHeight - ind.offsetHeight) / 2);
    // The first placement, and every one while the bar is off, is not a move: no slide.
    if (!laidOut || !ind.classList.contains("is-on") || reduced()) {
      ind.style.transition = "none";
      ind.style.transform = "translateY(" + y + "px)";
      void ind.offsetWidth;
      ind.style.transition = "";
      laidOut = true;
    } else {
      ind.style.transform = "translateY(" + y + "px)";
    }
    ind.classList.add("is-on");
  }

  // One paint per frame however many surfaces open or close in it.
  let queued = false;
  function schedule() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => {
      queued = false;
      paint();
    });
  }
  // The selected overlays and the rail items show and hide through `hidden`.
  // When an optional tool arrives, it can move the selected item without resizing the rail.
  // Ignore hidden attributes elsewhere so the conversation never pays for a rail layout read.
  const WATCHED = new Set(["bugdock", "search-overlay", "dictation-sheet"]);
  new MutationObserver((records) => {
    for (const { target } of records) {
      if (WATCHED.has(target.id) || (nav.contains(target) && target.matches(".nr-item"))) return schedule();
    }
  }).observe(document.body, {
    subtree: true,
    attributes: true,
    attributeFilter: ["hidden"],
  });
  new ResizeObserver(schedule).observe(nav);

  // A chat or company chosen anywhere — the sidebar, a new chat, a RichFinder result — is the
  // conversation, so a page steps aside for it.
  document.addEventListener("click", (e) => {
    if (page === "chats" || !e.target.closest) return;
    if (e.target.closest("#rail-nav, #rail-new-thread, #new-chat-menu, #search-results, #rail-wordmark")) showPage("chats");
  }, true);

  // ---- the tooltip -----------------------------------------------------------------------------
  let tipFor = null;
  function showTip(b) {
    if (!tip || !b || !b.dataset.tip) return;
    tipFor = b;
    tip.textContent = b.dataset.tip;
    if (b.dataset.kbd) {
      const k = document.createElement("kbd");
      k.textContent = b.dataset.kbd;
      tip.appendChild(k);
    }
    tip.hidden = false;
    const r = b.getBoundingClientRect();
    tip.style.left = Math.round(r.right + 12) + "px";
    tip.style.top = Math.round(r.top + r.height / 2 - tip.offsetHeight / 2) + "px";
    b.setAttribute("aria-describedby", "nr-tip");
    void tip.offsetWidth;
    tip.classList.add("is-on");
  }
  function hideTip() {
    if (!tip) return;
    if (tipFor) tipFor.removeAttribute("aria-describedby");
    tipFor = null;
    tip.classList.remove("is-on");
    tip.hidden = true;
  }
  const tipTarget = (e) => {
    const b = e.target && e.target.closest ? e.target.closest(".nr-item[data-tip]") : null;
    return b && nav.contains(b) ? b : null;
  };
  nav.addEventListener("pointerover", (e) => {
    const b = tipTarget(e);
    if (b && b !== tipFor) showTip(b);
  });
  nav.addEventListener("pointerout", (e) => {
    const b = tipTarget(e);
    if (b && !b.contains(e.relatedTarget) && b !== document.activeElement) hideTip();
  });
  nav.addEventListener("focusin", (e) => {
    const b = tipTarget(e);
    if (b && b.matches(":focus-visible")) showTip(b);
  });
  nav.addEventListener("focusout", hideTip);
  window.addEventListener("blur", hideTip);

  // ---- the arrow keys --------------------------------------------------------------------------
  // The rail is one landmark; Up and Down move along it, wrapping. On the resources square Down
  // is its own (the Ink/Readout menu), which `resources.js` answers before this sees it.
  nav.addEventListener("keydown", (e) => {
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    const list = Array.from(nav.querySelectorAll(".nr-item, #res-square, #rom-square")).filter((n) => !n.hidden && n.getClientRects().length);
    const at = list.indexOf(document.activeElement);
    if (at < 0) return;
    e.preventDefault();
    list[(at + (e.key === "ArrowDown" ? 1 : list.length - 1)) % list.length].focus();
  });

  // ---- RichScribe's presence and its dot -------------------------------------------------------
  // `dictation.js` says whether RichScribe is in this build and whether it waits on a Mac
  // permission; an item that opens nothing is never shown.
  /// ROUND 70: RichScribe's item arrives in the rail when the voice & video tools it runs on are in,
  /// on a first install at the moment the setup sheet's strip says RichScribe is Ready. `main.js`
  /// says so from setup's own answer; until it has, nothing is withheld.
  let scribeToolsIn = true;
  let scribeState = null;
  function setScribeTools(present) {
    const was = scribeToolsIn;
    scribeToolsIn = !!present;
    if (was === scribeToolsIn) return;
    setScribe(scribeState);
    const arrived = scribeToolsIn && item("scribe") && !item("scribe").hidden;
    const b = arrived && item(window.RichNavMore ? window.RichNavMore.seat("scribe") : "scribe");
    if (b) {
      b.classList.remove("suite-new");
      void b.offsetWidth;
      b.classList.add("suite-new");
    }
  }
  function setScribe(state) {
    scribeState = state;
    const b = item("scribe");
    if (!b) return;
    const available = !!(state && state.available) && scribeToolsIn;
    const needs = available && !!state.needsPermission;
    b.hidden = !available;
    b.querySelector(".nr-dot").hidden = !needs;
    b.setAttribute("aria-label", needs ? "RichScribe, needs a Mac permission" : "RichScribe");
    b.dataset.tip = needs ? "RichScribe · needs a permission" : "RichScribe";
    if (tipFor === b) showTip(b);
    schedule();
  }

  // ---- RichCleaner's dot ---------------------------------------------------------------------
  /// ROUND 145 rule 9: while RichCleaner is on and something it needs is missing, its item carries
  /// the gold dot RichScribe's uses and says so (`cleaner-settings.js` reads the state).
  function setCleaner(state) {
    const b = item("cleaner");
    if (!b) return;
    const needs = !!(state && state.needs);
    const dot = b.querySelector(".nr-dot");
    if (dot) dot.hidden = !needs;
    b.setAttribute("aria-label", needs ? "RichCleaner, needs you" : "RichCleaner");
    b.dataset.tip = needs ? "RichCleaner · needs you" : "RichCleaner";
    if (tipFor === b) showTip(b);
  }

  // ---- your name -------------------------------------------------------------------------------
  /// `main.js` hands over the identity it reads (`get_user_identity`): initials in a filled
  /// circle, or with no name a plain person outline, never invented letters.
  function setIdentity(who) {
    const b = item("me");
    if (!b) return;
    const name = who && who.name && who.name.trim() ? who.name.trim() : "";
    b.classList.toggle("is-unset", !name);
    document.getElementById("nr-initials").textContent = name ? who.initials || "" : "";
    b.setAttribute("aria-label", name ? name + ", open Settings" : "Set your name, open Settings");
    b.dataset.tip = name || "Set your name";
    if (tipFor === b) showTip(b);
  }

  window.RichNavRail = {
    paint: schedule,
    setScribe,
    setScribeTools,
    setCleaner,
    setIdentity,
    showPage,
    /// What a press on a place of the rail steps aside (`clearForRail`), for Customize sidebar.
    stepAside: () => clearForRail("more"),
    registerToolPage(name, title, surface, { onShow, onHide } = {}) {
      const crumb = document.getElementById("page-crumb");
      pages.set(name, {
        show() {
          window.RichHome?.hide?.(name);
          surface.hidden = false;
          document.body.classList.add("page-open");
          crumb.textContent = title;
          crumb.hidden = false;
          surface.querySelector("h1").focus({ preventScroll: true });
          onShow?.();
        },
        hide() {
          surface.hidden = true;
          document.body.classList.remove("page-open");
          crumb.hidden = true;
          onHide?.();
        },
      });
    },
    get page() {
      return page;
    },
    get selected() {
      return selected();
    },
    /// A feature's own page (`{ show(), hide() }`), reached from its rail item.
    registerPage(name, host) {
      pages.set(name, host || {});
    },
  };

  document.body.dataset.page = page;
  paint();
})();
