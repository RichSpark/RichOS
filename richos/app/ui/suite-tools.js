"use strict";
// Round 117.2: the first-run tool strip, install progress and onboarding card.
(function () {
  const TOOLS = {
    scribe: {
      name: "RichScribe",
      icon: "assets/app-icons/richscribe-128.png",
      rail: "nr-scribe",
      line: "Talk instead of typing, anywhere on this Mac. A free & private/local replacement for Wispr Flow. It saves you $140+/year👍",
      what: "Talk instead of typing, in any app on this Mac. A free & private/local replacement for Wispr Flow (saves you $140+/year).",
    },
    brief: {
      name: "RichBrief",
      icon: "assets/app-icons/richbrief-128.png",
      rail: null,
      line: "Automatic meeting notes whenever you want. A free & private Granola Business replacement that saves you $160+/year👍",
      what: "When a call starts, press a button. And when it ends, you'll have the notes & more.",
      where: "Comes to you when a call starts",
    },
    finder: {
      name: "RichFinder",
      icon: "assets/app-icons/richfinder-128.png",
      rail: "nr-finder",
      line: "Instantly find everything. Even if you don't remember anything. Just describe what you want and RichFinder will find it!",
      what: "Instantly find everything. Even if you don't remember anything.",
      where: "RichFinder lives here",
      railKey: "⌘K",
    },
    cleaner: {
      name: "RichCleaner",
      icon: "assets/app-icons/richcleaner-128.png",
      rail: "nr-cleaner",
      line: "Never organize another screenshot or file again. Just click it, hit your RichScribe key, say a few words and you're done!",
      what: "Auto-cleans your desktop! Never organize another screenshot again.",
      where: "RichCleaner lives here",
    },
    files: {
      name: "RichFiles",
      icon: "assets/app-icons/richfiles-128.png",
      rail: "nr-richfiles",
      line: "The best free & open-source file manager for Mac. You'll never want to use Apple's Finder for the rest of your LIFE!",
      what: "The best free & open-source file manager for Mac.",
      where: "RichFiles lives here",
    },
    glance: {
      name: "RichGlance",
      icon: "assets/app-icons/richglance-128.png",
      rail: "nr-glance",
      line: "The best free & open-source screenshot tool for Mac. Everything you've been missing from Apple's standard screenshot tool.",
      what: "A better screenshot tool and a super-fast image viewer.",
      where: "RichGlance lives here",
    },
    desktop: {
      name: "RichDesktop",
      icon: "assets/app-icons/richdesktop-128.png",
      rail: "nr-richdesktop",
      line: "What if you could have a 10x better desktop UX? Would you want to make your life easier and more fun?",
      what: "What if you could have a 10 times better desktop experience?",
      where: "RichDesktop lives here",
      railKey: "⌃⌥Space",
    },
    pass: {
      name: "RichPass",
      icon: "assets/app-icons/richpass-128.png",
      rail: "nr-pass",
      line: "Safer than any password manager. A smart and secure way to re-generate unbreakable passwords from scratch without saving any.",
      what: "Unbreakable passwords from scratch without saving any.",
      where: "RichPass lives here",
    },
  };
  const ORDER = ["scribe", "brief", "finder", "cleaner", "files", "glance", "desktop", "pass"];
  /// ROUND 117.2: the setup sheet and the sheet while things install put RichDesktop sixth and
  /// RichGlance seventh; the card keeps the order above.
  const STRIP_ORDER = ["scribe", "brief", "finder", "cleaner", "files", "desktop", "glance", "pass"];
  const WORKING = ORDER.slice(1);
  /// What each turns Ready on while things install: the six that run on the engine when it is in,
  /// RichScribe and RichBrief when the voice & video tools are in too.
  const NEEDS_VOICE = new Set(["scribe", "brief"]);

  const STRIP_HEAD = "Eight tools come with me, free.";
  const WAITING = "Waiting";
  const READY = "Ready";
  /// Rich's note, after he says he is reading up, and after Not now to onboarding (the CEO's words).
  const NOTE_READING = "One more thing: eight tools came with me. Six are already working, but RichScribe (which also powers RichCleaner) wants your OK.";
  const NOTE_DECLINED = "One more thing, then I'm out of your way: eight tools came with me. Six are already working, but RichScribe (which also powers RichCleaner) wants your OK.";
  const TURN_ON = "Turn on RichScribe";
  const NOT_NOW = "Not now";
  const ON = "On";
  const KEY_QUESTION = "Which key starts it?";
  const KEY_HINT = "Tap once to start, once more to stop. Nothing to hold down. Any function key works.";
  const MIC_NAME = "Microphone.";
  const MIC_WHY = "So I can hear you, only while you dictate.";
  const AX_NAME = "Accessibility.";
  const AX_WHY = "So I can type your words where your cursor is, in any app.";
  const ALLOW = "Allow";
  const ALLOWED = "Allowed";
  const ASKING = "macOS is asking you";
  const DENIED = "Not allowed";
  const OPEN_SETTINGS = "Open System Settings";
  const STARTING = "Starting RichScribe…";
  const READY_BEFORE = "RichScribe is on. Click into any app, press ";
  const READY_AFTER = " and talk. Your voice is transcribed on this Mac.";
  const TRY = "Try it here";
  const REST_HEAD = "Already working";
  const BRIEF_HEAD = "RichBrief · what you will see";
  const BRIEF_TITLE = "Call detected in Zoom.";
  const BRIEF_TAKE = "Take Notes";
  const BRIEF_ASIDE = "Not this one";
  const HINT_BEFORE = "Or just say it: press ";
  const HINT_AFTER = " and talk.";
  const TALK_NOW = "Talk now";
  /// Said when the bar could not be started from a button: the key still works.
  const PRESS_THE_KEY = (key) => "Press " + key + " and talk.";

  function el(tag, cls, text) {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }
  function icon(id, cls) {
    const img = el("img", cls);
    img.src = TOOLS[id].icon;
    img.alt = "";
    return img;
  }
  function kcap(text) {
    return el("kbd", "suite-kcap", text);
  }

  // ---- the strip ---------------------------------------------------------------------------
  /// The strip for the first sheet (`arrive` false: eight buttons and the line under them) or for
  /// the sheet while things install (`arrive` true: eight icons, each Waiting until it is in).
  function strip(arrive) {
    const box = el("div", "suite-strip" + (arrive ? " suite-strip--arrive" : ""));
    box.appendChild(el("p", "suite-strip-head", STRIP_HEAD));
    const icons = el("div", "suite-icons");
    if (arrive) icons.setAttribute("role", "list");
    const line = arrive ? null : el("p", "suite-line");
    if (line) line.setAttribute("aria-live", "polite");
    function pick(id) {
      icons.querySelectorAll(".suite-ico").forEach((b) => {
        const on = b.dataset.tool === id;
        b.classList.toggle("is-on", on);
        b.setAttribute("aria-pressed", String(on));
      });
      line.replaceChildren(el("b", null, TOOLS[id].name + "."), " " + TOOLS[id].line);
    }
    for (const id of STRIP_ORDER) {
      const b = el(arrive ? "div" : "button", "suite-ico");
      b.dataset.tool = id;
      if (arrive) b.setAttribute("role", "listitem");
      else b.type = "button";
      b.appendChild(icon(id));
      if (arrive) {
        const tick = el("span", "suite-ico-tick", "✓");
        tick.setAttribute("aria-hidden", "true");
        b.appendChild(tick);
      }
      b.appendChild(el("span", "suite-ico-name", TOOLS[id].name));
      if (arrive) b.appendChild(el("span", "suite-ico-state", WAITING));
      // ROUND 117.1: while the showing pointer runs, a pointer that is not moving (the window
      // drawn under it) does not take the line away from it; a real move of more than 30px ends
      // the showing first (`tour`).
      else {
        b.addEventListener("mouseenter", () => {
          if (!box.classList.contains("is-touring")) pick(id);
        });
        b.addEventListener("focus", () => pick(id));
        b.addEventListener("click", () => pick(id));
      }
      icons.appendChild(b);
    }
    box.appendChild(icons);
    if (line) {
      box.appendChild(line);
      pick("scribe");
      box.pick = pick;
    }
    return box;
  }

  // ---- the setup sheet in a short window -------------------------------------------------------
  /// Sets the setup panel's `--fit` (suite-tools.css): 1 is round 117.2's sheet as drawn, 0 its
  /// tightest spacing and smallest icons. Everything `--fit` moves is linear in it and changes no
  /// line breaks, so the panel's height is linear too: measured once at 1 and once at 0, the value
  /// that fills the room exactly is worked out, not searched for. The room is the overlay less its
  /// bottom padding and the smallest top gap, the same sum as the panel's `max-height`. Sheets that
  /// fit at 1 stay at 1; one that does not fit even at 0 (very large text) scrolls, as before.
  /// Watches the window and the panel, so a resize, a font arriving or new words refit it; the
  /// work runs on the next frame, never inside the observer's own delivery.
  function fit(panel) {
    if (!panel || panel.__fit) return;
    const sheet = panel.parentElement;
    let frame = 0;
    const run = () => {
      frame = 0;
      if (sheet.hidden || !sheet.clientHeight) return;
      const s = panel.style;
      // Measured with no scrollbar at either end: where the Mac shows scroll bars always, an
      // overflowing panel draws one, the words wrap narrower and the sheet grows (seen in the test
      // VM at 1280 x 800: one pixel to scroll and a scrollbar at the fitted value).
      s.overflowY = "hidden";
      s.setProperty("--fit", "1");
      const full = panel.scrollHeight;
      s.setProperty("--fit", "0");
      const tight = panel.scrollHeight;
      // `scrollHeight` leaves out the panel's border and is rounded, hence the border and 2px.
      const room = sheet.clientHeight - parseFloat(getComputedStyle(sheet).paddingBottom) -
        (parseFloat(getComputedStyle(sheet, "::before").minHeight) || 0) -
        (panel.offsetHeight - panel.clientHeight) - 2;
      let k = 1;
      if (full > room && full > tight) k = Math.max(0, Math.min(1, (room - tight) / (full - tight)));
      s.setProperty("--fit", String(Math.floor(k * 1000) / 1000));
      s.overflowY = "";
    };
    const soon = () => { if (!frame) frame = requestAnimationFrame(run); };
    const watch = new ResizeObserver(soon);
    watch.observe(sheet);
    watch.observe(panel);
    panel.__fit = soon;
    soon();
  }

  // ---- ROUND 117.1: the showing pointer --------------------------------------------------------
  /// 800 ms after the setup sheet opens, a big pointer (not the user's; it never follows the mouse)
  /// appears on RichScribe, rests 1.5 s on each tool and glides to the next: along the top row to
  /// RichCleaner, down to RichPass, back along the second row to RichFiles, then up to RichScribe,
  /// where it goes. Each time it arrives, the line under the strip says what that tool does, as it
  /// does for a real pointer, and a small copy of the icon drops from the tool to the line while the
  /// line rings once, because in two rows the top row sits far from the line. Once the pointer has
  /// reached RichBrief, the real mouse more than 30px over this window from where it first moved
  /// ends the tour; movement outside the window never does, and a mouse that leaves the window is
  /// measured afresh from where it comes back in. This gives the user time to see the pointer move
  /// to another tool. A click or a key ends it at once.
  /// Returns a function that ends it. `box` is the setup strip.
  const TOUR = { startMs: 800, restMs: 1500, outMs: 600, cancelPx: 30 };
  /// The order the CEO gave: icon 1, 2, 3, 4, then 8, 7, 6, 5, then back to 1. ROUND 117.2: by
  /// place, so with RichGlance seventh and RichDesktop sixth it is RichPass, RichGlance, RichDesktop.
  const TOUR_PATH = ["scribe", "brief", "finder", "cleaner", "pass", "glance", "desktop", "files", "scribe"];
  const POINTER_SVG =
    '<svg viewBox="0 0 22 32" width="38" height="55" aria-hidden="true" focusable="false">' +
    '<path d="M2 2 L2 24.5 L7.6 19.4 L11.4 28.4 L15.2 26.8 L11.5 18 L19 18 Z" ' +
    'fill="#000" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>';

  function tour(box) {
    if (!box || !box.pick) return () => {};
    const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const line = box.querySelector(".suite-line");
    const opened = performance.now();
    let startMs = null;
    let visits = 0;
    const timers = [];
    let frame = 0, ended = false, pointer = null, ghost = null, at = null;
    let anchor = null, tip = 1;
    const later = (fn, ms) => timers.push(setTimeout(fn, ms));
    const ico = (id) => box.querySelector('.suite-ico[data-tool="' + id + '"]');
    /// Where the tip rests on a tool: on the picture, right of its middle and high enough that the
    /// pointer leaves the tool's name readable under it.
    function spot(id) {
      const r = ico(id).querySelector("img").getBoundingClientRect();
      return { x: r.left + r.width * 0.66, y: r.top + r.height * 0.36 };
    }
    function place(p) { pointer.style.transform = "translate3d(" + (p.x - 4 * tip) + "px," + (p.y - 4 * tip) + "px,0)"; }

    function end(outcome = "sheet_closed", movedPx = null) {
      if (ended) return;
      ended = true;
      timers.forEach(clearTimeout);
      cancelAnimationFrame(frame);
      box.classList.remove("is-touring");
      document.removeEventListener("mousemove", onMove, true);
      document.removeEventListener("mouseout", onLeave, true);
      document.removeEventListener("pointerdown", onPress, true);
      document.removeEventListener("keydown", onKey, true);
      pointer?.remove();
      ghost?.remove();
      line.classList.remove("is-told");
      window.RichBridge?.invoke("setup_tour_diagnostic", {
        outcome, startMs, visits, reducedMotion: reduce, elapsedMs: Math.round(performance.now() - opened), movedPx,
      }).catch(() => {});
    }
    /// Distance, not a sum of deltas: WebKit sends at most one `mousemove` a frame and its
    /// `movementX`/`movementY` keep only part of a fast mouse's reports, but `clientX`/`clientY`
    /// are always where the pointer is. So the tour measures how far the pointer is from where it
    /// was at its first move over the window after the tour reached RichBrief. Leaving the window
    /// (a move reported outside it or on its outermost pixel, or `mouseout` with nothing under the
    /// pointer) drops that point, so the jump back in is never counted: the first move after
    /// re-entry is the new start.
    function onMove(e) {
      if (visits < 2 || !e.isTrusted) return;
      const { clientX: x, clientY: y } = e;
      if (x < 1 || y < 1 || x >= window.innerWidth - 1 || y >= window.innerHeight - 1) {
        anchor = null;
        return;
      }
      if (!anchor) { anchor = { x, y }; return; }
      const moved = Math.hypot(x - anchor.x, y - anchor.y);
      if (moved > TOUR.cancelPx) end("mouse_moved", Math.round(moved));
    }
    function onLeave(e) { if (!e.relatedTarget) anchor = null; }
    function onPress(e) { if (e.isTrusted) end("pointer_pressed"); }
    function onKey(e) { if (e.isTrusted) end("key_pressed"); }

    /// The pointer has arrived on `id`: the line changes as for a real pointer, and the cue runs.
    function arrive(id) {
      visits += 1;
      box.pick(id);
      if (reduce) return;
      // The words rise in (CSS on .suite-line-in).
      const words = document.createElement("span");
      words.className = "suite-line-in";
      words.append(...line.childNodes);
      line.replaceChildren(words);
      // A small copy of the icon drops from the tool to the start of the line.
      const from = ico(id).querySelector("img").getBoundingClientRect();
      const to = line.getBoundingClientRect();
      ghost?.remove();
      const g = ghost = icon(id, "suite-ghost");
      g.setAttribute("aria-hidden", "true");
      g.style.left = from.left + "px";
      g.style.top = from.top + "px";
      g.style.width = from.width + "px";
      g.style.height = from.height + "px";
      document.body.appendChild(g);
      // It lands on the start of the line, where the tool's name now is, and melts into it.
      const dx = to.left - 18 - from.left, dy = to.top - 14 - from.top;
      const fly = g.animate([
        { transform: "translate(0,0) scale(1)", opacity: 1 },
        { transform: "translate(" + dx * 0.6 + "px," + dy * 0.5 + "px) scale(.66)", opacity: 1, offset: 0.55 },
        { transform: "translate(" + dx * 0.95 + "px," + dy * 0.95 + "px) scale(.46)", opacity: 0.9, offset: 0.8 },
        { transform: "translate(" + dx + "px," + dy + "px) scale(.4)", opacity: 0 },
      ], { duration: 560, easing: "cubic-bezier(.45,0,.3,1)" });
      fly.onfinish = () => {
        g.remove();
        if (ghost === g) ghost = null;
      };
      later(() => {
        line.classList.remove("is-told");
        void line.offsetWidth;
        line.classList.add("is-told");
      }, 380);
    }

    /// Glides from where the pointer is to `id` on a gentle curve, then calls `done`.
    function glide(id, done) {
      const a = at, b = spot(id);
      const d = Math.hypot(b.x - a.x, b.y - a.y);
      const ms = reduce ? 0 : Math.max(620, Math.min(1000, 420 + d * 1.1));
      // The bend: a little to one side of the straight line, as a hand moves.
      const c = { x: (a.x + b.x) / 2 + (b.y - a.y) * 0.12, y: (a.y + b.y) / 2 - (b.x - a.x) * 0.12 };
      const t0 = performance.now();
      (function step(now) {
        if (ended) return;
        const k = ms ? Math.min(1, (now - t0) / ms) : 1;
        const e = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
        const u = 1 - e;
        at = { x: u * u * a.x + 2 * u * e * c.x + e * e * b.x, y: u * u * a.y + 2 * u * e * c.y + e * e * b.y };
        place(at);
        if (k < 1) frame = requestAnimationFrame(step);
        else done();
      })(t0);
    }

    function visit(i) {
      if (ended) return;
      const id = TOUR_PATH[i];
      glide(id, () => {
        arrive(id);
        if (i === TOUR_PATH.length - 1) {
          // Back on RichScribe: the showing is over and the pointer goes.
          later(() => {
            pointer.classList.add("is-going");
            later(() => end("complete"), 320);
          }, TOUR.outMs);
          return;
        }
        later(() => visit(i + 1), TOUR.restMs);
      });
    }

    box.classList.add("is-touring");
    document.addEventListener("mousemove", onMove, true);
    document.addEventListener("mouseout", onLeave, true);
    document.addEventListener("pointerdown", onPress, true);
    document.addEventListener("keydown", onKey, true);
    later(() => {
      if (!box.isConnected) return end();
      startMs = Math.round(performance.now() - opened);
      pointer = el("div", "suite-pointer");
      pointer.setAttribute("aria-hidden", "true");
      pointer.innerHTML = POINTER_SVG;
      // Where the sheet has compacted its icons (`fit`), the pointer keeps its size to them, so it
      // still leaves the name under a tool readable.
      tip = Math.min(1, ico(TOUR_PATH[0]).querySelector("img").offsetWidth / 56);
      if (tip < 1) {
        const svg = pointer.firstElementChild;
        svg.setAttribute("width", String(38 * tip));
        svg.setAttribute("height", String(55 * tip));
      }
      document.body.appendChild(pointer);
      at = spot(TOUR_PATH[0]);
      place(at);
      arrive(TOUR_PATH[0]);
      later(() => visit(1), TOUR.restMs);
    }, TOUR.startMs);
    return end;
  }

  /// While things install: which have arrived. `engine` is true once every piece but the voice &
  /// video tools is in; `voice` once they are in too. Drawn from the rows each time, both ways:
  /// the sheet measures its finished height by marking every row done for one instant
  /// (`lockSetupHeight`), and the strip follows the rows back.
  function arrive(box, engine, voice) {
    if (!box) return;
    box.querySelectorAll(".suite-ico").forEach((b) => {
      const ready = NEEDS_VOICE.has(b.dataset.tool) ? voice && engine : engine;
      if (ready === b.classList.contains("is-in")) return;
      b.classList.toggle("is-in", ready);
      b.querySelector(".suite-ico-state").textContent = ready ? READY : WAITING;
    });
  }

  // ---- where a tool lives ------------------------------------------------------------------
  /// Its item in the navigation rail lights and is named, or the three dots that hold it; RichBrief, which has no item, shows the
  /// prompt it brings when a call starts (meeting-panel.js draws the real one).
  function whereOff() {
    document.querySelectorAll(".suite-where, .suite-brief").forEach((n) => n.remove());
    document.querySelectorAll("#nav-rail .suite-here").forEach((n) => n.classList.remove("suite-here"));
    document.querySelectorAll(".suite-tile.is-shown").forEach((n) => n.classList.remove("is-shown"));
  }
  function whereOn(id, tile) {
    whereOff();
    const t = TOOLS[id];
    tile.classList.add("is-shown");
    if (!t.rail) {
      const p = el("div", "suite-brief");
      p.setAttribute("aria-hidden", "true");
      const head = el("div", "suite-brief-head");
      const img = icon("brief");
      head.append(img, el("span", null, BRIEF_HEAD));
      const acts = el("div", "suite-brief-acts");
      acts.append(el("span", null, BRIEF_TAKE), el("span", null, BRIEF_ASIDE));
      p.append(head, el("p", "suite-brief-title", BRIEF_TITLE), acts, el("div", "suite-brief-life"));
      document.body.appendChild(p);
      return;
    }
    const tool = document.getElementById(t.rail);
    if (!tool || tool.hidden) return;
    const seat = window.RichNavMore ? window.RichNavMore.seat(tool.dataset.item) : tool.dataset.item;
    const item = document.getElementById("nr-" + seat);
    if (!item || !item.getClientRects().length) return;
    item.classList.add("suite-here");
    const r = item.getBoundingClientRect();
    const key = t.rail === "nr-finder" ? tool.dataset.kbd : t.railKey;
    const w = el("div", "suite-where", key ? t.where + " · " + key : t.where);
    w.setAttribute("aria-hidden", "true");
    w.style.top = r.top + r.height / 2 + "px";
    w.style.left = r.right + 8 + "px";
    document.body.appendChild(w);
  }

  // ---- the tools card ----------------------------------------------------------------------
  const dictation = () => (window.RichDictation && window.RichDictation.card) || null;
  /// Whether this Mac can turn speech into words yet (`main.js` says so from `voice_readiness`):
  /// RichScribe is shown as working only once its speech model is in, never before.
  let voiceReady = false;
  function setVoiceReady(ready) {
    if (voiceReady === !!ready) return;
    voiceReady = !!ready;
    window.dispatchEvent(new CustomEvent("richos:dictation-state"));
  }
  const works = (s) => !!(s && s.works && voiceReady);

  /// Puts the cursor in the message box and starts RichScribe's bar there, so what is said lands
  /// in the box. When the bar cannot be started from here, the key still works, and he is told so.
  async function talkHere() {
    const input = document.getElementById("input");
    if (input) {
      input.focus();
      const end = input.value.length;
      try { input.setSelectionRange(end, end); } catch (_) { /* not a text field */ }
    }
    const d = dictation();
    const s = d && d.status();
    const started = d ? await d.listen() : false;
    if (started !== true && window.RichSettings && window.RichSettings.toast) {
      window.RichSettings.toast(PRESS_THE_KEY(s ? "F" + s.key : "your RichScribe key"));
    }
  }

  /// The card: built once per note and kept, so what he has opened stays open while the
  /// conversation around it is drawn again. It paints itself from RichScribe's own state.
  function card() {
    const c = el("div", "suite-card");
    let open = false;

    const lead = el("div", "suite-lead");
    const leadText = el("div");
    leadText.append(el("p", "suite-lead-name", TOOLS.scribe.name), el("p", "suite-lead-what", TOOLS.scribe.what));
    const acts = el("div", "suite-lead-acts");
    lead.append(icon("scribe"), leadText, acts);

    const turn = el("div", "suite-turn");
    const turnClip = el("div");
    const turnIn = el("div", "suite-turn-in");
    const q = el("p", "suite-turn-q", KEY_QUESTION);
    q.id = "suite-key-q";
    const keys = el("div", "suite-keys");
    keys.setAttribute("role", "radiogroup");
    keys.setAttribute("aria-labelledby", "suite-key-q");
    for (let n = 1; n <= 12; n++) {
      const b = el("button", "suite-key", "F" + n);
      b.type = "button";
      b.id = "suite-key-" + n;
      b.dataset.k = String(n);
      b.setAttribute("role", "radio");
      b.addEventListener("click", () => { const d = dictation(); if (d) d.setKey(n); });
      keys.appendChild(b);
    }
    const perms = ["microphone", "accessibility"].map((pane) => {
      const row = el("div", "suite-perm");
      row.dataset.perm = pane;
      const mark = el("span", "suite-perm-mark");
      mark.setAttribute("aria-hidden", "true");
      const words = el("span");
      words.append(el("span", "suite-perm-name", pane === "microphone" ? MIC_NAME : AX_NAME), " ",
        el("span", "suite-perm-why", pane === "microphone" ? MIC_WHY : AX_WHY));
      const state = el("span", "suite-perm-state");
      row.append(mark, words, state);
      return row;
    });
    const starting = el("p", "suite-turn-hint suite-starting", STARTING);
    turnIn.append(q, keys, el("p", "suite-turn-hint", KEY_HINT), ...perms, starting);
    turnClip.appendChild(turnIn);
    turn.appendChild(turnClip);

    const ready = el("div", "suite-ready");
    const readyLine = el("p");
    const readyKey = kcap("F1");
    readyLine.append(READY_BEFORE, readyKey, READY_AFTER);
    const tryBtn = el("button", "desk-btn suite-try", TRY);
    tryBtn.type = "button";
    tryBtn.id = "suite-try";
    tryBtn.addEventListener("click", talkHere);
    ready.append(readyLine, tryBtn);

    const rest = el("div", "suite-rest");
    const tiles = el("div", "suite-tiles");
    for (const id of WORKING) {
      const t = TOOLS[id];
      const b = el("button", "suite-tile");
      b.type = "button";
      b.dataset.tool = id;
      const name = el("span", "suite-tile-name", t.name);
      const text = el("span");
      text.append(name, el("span", "suite-tile-what", t.what));
      b.append(icon(id), text);
      b.setAttribute("aria-label", t.name + ". " + t.what + " " + t.where);
      for (const ev of ["mouseenter", "focus", "click"]) b.addEventListener(ev, () => whereOn(id, b));
      for (const ev of ["mouseleave", "blur"]) b.addEventListener(ev, whereOff);
      tiles.appendChild(b);
    }
    rest.append(el("p", "suite-rest-head", REST_HEAD), tiles);

    c.append(lead, turn, ready, rest);
    // It arrives once. The conversation puts the same card back each time it is drawn, and a
    // CSS animation starts again on every insertion, so it is settled after its first run.
    c.addEventListener("animationend", (e) => { if (e.target === c) c.classList.add("is-settled"); });

    function permState(row, value) {
      const pane = row.dataset.perm;
      const mark = row.querySelector(".suite-perm-mark");
      const state = row.querySelector(".suite-perm-state");
      row.classList.toggle("is-ok", value === "allowed");
      mark.textContent = value === "allowed" ? "✓" : "";
      const drawn = state.dataset.drawn;
      if (drawn === value) return;
      state.dataset.drawn = value;
      state.replaceChildren();
      if (value === "allowed") state.appendChild(el("span", "suite-perm-ok", ALLOWED));
      else if (value === "asking") state.appendChild(el("span", "suite-perm-wait", ASKING));
      else if (value === "denied") {
        state.appendChild(el("span", "suite-perm-no", DENIED));
        const settings = el("button", "desk-btn", OPEN_SETTINGS);
        settings.type = "button";
        settings.id = "suite-open-" + pane;
        settings.addEventListener("click", () => { const d = dictation(); if (d) d.openSettings(pane); });
        state.appendChild(settings);
      } else {
        const allow = el("button", "desk-btn", ALLOW);
        allow.type = "button";
        allow.id = "suite-allow-" + pane;
        allow.addEventListener("click", () => { const d = dictation(); if (d) d.allow(pane); });
        state.appendChild(allow);
      }
    }

    function paint() {
      const d = dictation();
      const s = d ? d.status() : null;
      const working = works(s);
      const phase = working ? "on" : open ? "choosing" : "off";
      if (c.dataset.phase !== phase) {
        c.dataset.phase = phase;
        acts.replaceChildren();
        if (phase === "on") {
          const badge = el("span", "suite-on");
          const tick = el("i", null, "✓");
          tick.setAttribute("aria-hidden", "true");
          badge.append(tick, ON);
          acts.appendChild(badge);
        } else if (phase === "choosing") {
          const no = el("button", "desk-btn", NOT_NOW);
          no.type = "button";
          no.id = "suite-not-now";
          no.addEventListener("click", () => { open = false; paint(); document.getElementById("suite-turn-on")?.focus(); });
          acts.appendChild(no);
        } else {
          const on = el("button", "desk-btn desk-btn--confirm", TURN_ON);
          on.type = "button";
          on.id = "suite-turn-on";
          on.addEventListener("click", () => {
            open = true;
            paint();
            const d = dictation();
            const now = d && d.status();
            // Nothing left to ask (both granted already, say after it was switched off in
            // Settings): the press turns it on, and the card shows Allowed twice and "Starting
            // RichScribe…" until it works.
            if (now && now.mic === "allowed" && now.ax === "allowed") d.start();
            const k = keys.querySelector('[aria-checked="true"]') || keys.firstChild;
            if (k) k.focus({ preventScroll: true });
          });
          acts.appendChild(on);
        }
      }
      turn.classList.toggle("is-open", phase === "choosing");
      turnClip.inert = phase !== "choosing";
      const key = s ? s.key : 1;
      keys.querySelectorAll(".suite-key").forEach((b) => b.setAttribute("aria-checked", String(Number(b.dataset.k) === key)));
      permState(perms[0], s ? s.mic : "unknown");
      permState(perms[1], s ? s.ax : "unknown");
      starting.hidden = !(s && s.mic === "allowed" && s.ax === "allowed" && !working);
      readyKey.textContent = "F" + key;
    }
    window.addEventListener("richos:dictation-state", paint);
    paint();
    c.paint = paint;
    return c;
  }

  /// Rich's note and its card, as one of his messages. `avatar` when it is his first on screen.
  function note(declined, avatar) {
    const art = el("article", "tl-rich suite-note");
    art.appendChild(el("span", "sr-only", "Rich said"));
    const meta = el("div", "tl-rich-meta");
    meta.appendChild(window.RichProfile.identity(avatar));
    art.append(meta, el("p", "tl-prose", declined ? NOTE_DECLINED : NOTE_READING), card());
    return art;
  }

  // ---- the line above the message box ------------------------------------------------------
  /// Paints `#voice-hint`: shown only when `show` and RichScribe works.
  function paintHint(box, show) {
    if (!box) return;
    const d = dictation();
    const s = d ? d.status() : null;
    const on = !!show && works(s);
    box.hidden = !on;
    if (!on) return;
    const key = "F" + s.key;
    if (box.dataset.key === key) return;
    box.dataset.key = key;
    const cap = box.querySelector(".suite-kcap");
    if (cap) { cap.textContent = key; return; }
    const talk = el("button", "suite-hint-talk", TALK_NOW);
    talk.type = "button";
    talk.id = "voice-hint-talk";
    talk.addEventListener("click", talkHere);
    box.replaceChildren(HINT_BEFORE, kcap(key), HINT_AFTER, " ", talk);
  }

  window.RichSuiteTools = { TOOLS, ORDER, strip, fit, tour, arrive, note, paintHint, whereOff, talkHere, setVoiceReady };
})();
