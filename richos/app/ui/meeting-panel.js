// MEETING NOTES' FLOATING PANEL (Granola PRD V4; the CEO's chosen design, richos-hq
// design/mockups/rounds/round-25.1, `#fl` and its script, ported as drawn).
//
// Rust (`src-tauri/src/meetings.rs`) owns the state and says what the panel shows; this page
// draws it, measures it and reports the window it needs (the panel's box plus room for its
// shadow), and Rust keeps the panel's right edge where it was on the display.
//
//   prompt    "Call detected in Zoom." / a calendar title with "Starts in 1 minute.", Take Notes
//             and Not this one; the hairline sweeps until an answer (it never expires).
//   bar       Not this one (or Escape) puts the prompt aside into the 8px voice bar: pointing at
//             its main part for 200 ms brings the card back, its grip drags it, its × closes the
//             prompt for good (that is the decline Rust records).
//   starting  "Starting…" until the capture says it is recording.
//   recording the breathing dot, "Recording meeting", Finish meeting, the time and Ask Rich; it
//             folds after five seconds and opens while pointed at or reached with Tab. One press
//             on Finish meeting ends RichBrief's recording, with no confirmation, and leaves the
//             call alone (richos-hq docs/prds/2026-12-14-richbrief-everyday-meetings.md line 33;
//             round 148 draws it in the place of the old two-press Stop).
//   problem   a sentence, a reason and its actions (permission, nothing recorded), beside the call.
//
// THE VOICE BAR'S LEVEL follows the call's sound (the CEO, 2026-10-13, answering
// esc-20261013T090538Z-8defdf42: "move with the call's sound as designed"). Rust reads it live
// through the system-audio tap (`richos-companion level`), only while the bar is up and only once a
// capture has shown he granted that access; nothing is recorded or kept. Its `meeting-level` events
// (rms, about 20 a second) drive the round's own motion: a quick attack and a slower release for
// the gold level, a slower glow behind it. Before the grant no event comes and the bar rests at the
// round's resting height (6%).
"use strict";

window.RichMeetingPanel = (function () {
  var tauri = window.__TAURI__ || null;
  var fl = document.getElementById("fl");
  var PAD = { top: 6, right: 10, bottom: 40, left: 24 };   // room for the panel's shadow
  var state = { view: "hidden" };
  var aside = false, hoverTimer = null, foldTimer = null, clock = null;

  function invoke(cmd, args) {
    if (tauri && tauri.core) return tauri.core.invoke(cmd, args || {}).catch(function () {});
    return Promise.resolve();
  }
  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }
  function fmt(s) { var m = Math.floor(s / 60), r = s % 60; return m + ":" + (r < 10 ? "0" : "") + r; }

  // ---- which company the call goes to (round 146) ----
  function svg(cls, d) { return '<svg class="' + cls + '" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + d + "</svg>"; }
  var ICO = {
    co: svg("cc-ico", '<path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'),
    none: svg("cc-ico cc-ico--none", '<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>'),
    held: svg("cc-ico", '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
    chev: svg("cc-chev", '<path d="m6 9 6 6 6-6"/>'),
    check: svg("cc-check", '<path d="M20 6 9 17l-5-5"/>'),
  };
  function icon(id) { return id === "none" ? ICO.none : id === "held" ? ICO.held : ICO.co; }
  var picking = false;
  function coButton(cls, f) {
    return '<button type="button" class="' + cls + (picking ? " is-open" : "") + '" data-act="pick" aria-haspopup="listbox" aria-expanded="' + picking + '">' +
      icon(f.current) + "<span>" + esc(f.button) + "</span>" + ICO.chev + "</button>";
  }
  function pickList(f) {
    if (!picking) return "";
    var o = function (id, label, sub) {
      return '<button type="button" role="option" class="fl-pick-o" data-pick="' + esc(id) + '" aria-selected="' + (id === f.current) + '">' + icon(id) +
        "<span><b>" + esc(label) + "</b>" + (sub ? "<small>" + esc(sub) + "</small>" : "") + "</span>" + ICO.check + "</button>";
    };
    return '<div class="fl-pick" role="listbox" aria-label="File this call under"><p class="fl-pick-h">File this call under</p>' +
      f.companies.map(function (c) { return o(c.id, c.name); }).join("") + '<div class="fl-pick-sep" role="presentation"></div>' +
      o("none", "Not a company call", "Stays in RichBrief, in no company") +
      (f.held ? o("held", "Decide after the call", "Rich files it or asks you once") : "") + "</div>";
  }
  function companyLine(f) {
    return f ? '<div class="fl-co"><span class="fl-co-k">' + esc(f.key) + "</span> " + coButton("fl-co-b", f) + "</div>" + pickList(f) : "";
  }
  function same(a, b) { return JSON.stringify(a || null) === JSON.stringify(b || null); }

  /// Tell Rust the window this panel needs, after layout (and again after a fold settles).
  /// SYNCHRONOUS, never in an animation frame: the window is hidden until this report shows it,
  /// and WebKit runs no animation frame for a window that has never been on screen, so a report
  /// waiting for one never came and the prompt never appeared (the installed app, walk run 7,
  /// 2026-10-13: "the panel window is built" and no "laid out" after it). Reading the layout box
  /// lays the card out on the spot, which is all the frame was waiting for; offsetWidth and
  /// offsetHeight are that box without the swap animation's transform, which a synchronous read
  /// would otherwise catch mid-flight.
  function report() {
    if (fl.hidden) { invoke("meeting_panel_laid_out", { w: 0, h: 0, aside: false }); return; }
    invoke("meeting_panel_laid_out", {
      w: fl.offsetWidth + PAD.left + PAD.right,
      h: fl.offsetHeight + PAD.top + PAD.bottom,
      aside: aside,
      number: state.number || null,
    });
  }
  fl.addEventListener("transitionend", function (e) { if (e.target === fl) report(); });
  // The card's size can settle after the first report (its typeface arriving, a swap ending):
  // once the window is on screen its frames run, and every change of size is reported again.
  if (window.ResizeObserver) new ResizeObserver(function () { if (!fl.hidden) report(); }).observe(fl);
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { if (!fl.hidden) report(); });

  function bump() { fl.classList.remove("swap"); void fl.offsetWidth; fl.classList.add("swap"); }
  function panel(cls, html, label) {
    stopFold(); aside = false;
    fl.removeAttribute("style");
    fl.hidden = false; fl.className = "fl" + (cls ? " " + cls : ""); fl.innerHTML = html;
    fl.setAttribute("aria-label", label); bump(); report();
  }
  function btns(list) {
    return '<div class="fl-actions">' + list.map(function (a) {
      return '<button type="button" class="desk-btn' + (a.primary ? " desk-btn--primary" : "") + (a.act === "earlier" ? " fl-earlier" : "") + '" data-act="' + esc(a.act) + '">' + esc(a.label) + "</button>";
    }).join("") + "</div>";
  }
  function card(title, sub, actions, life, extra) {
    // Round 124: the RichBrief icon in its own column, the name on the text column's first line.
    // Round 146: the company line (or the question's answers) is the last thing above the buttons.
    panel("", '<div class="fl-body fl-body--icon"><img class="fl-appicon" src="assets/app-icons/richbrief-128.png" width="50" height="50" alt="">' +
      '<div class="fl-text"><p class="fl-app-name">RichBrief</p>' +
      '<p class="fl-title">' + esc(title) + "</p>" + (sub ? '<p class="fl-sub">' + esc(sub) + "</p>" : "") + (extra || "") + btns(actions) + "</div></div>" +
      (life ? '<span class="fl-life" aria-hidden="true"><i></i></span>' : ""), "RichBrief: " + title);
  }
  function recLabel() { return state.filing && state.filing.key ? state.filing.key : "Recording meeting"; }
  // Show this once on the first live recording. Checking local storage
  // here never holds up capture or prevents the recording controls.
  let firstRecording;
  function firstUse(starting) {
    if (starting || picking) return false;
    if (firstRecording === undefined) {
      firstRecording = null;
      try {
        if (!localStorage.getItem("richbrief-recording-notice")) {
          firstRecording = state.startedAt;
          localStorage.setItem("richbrief-recording-notice", "seen");
        }
      } catch (_) { firstRecording = state.startedAt; }
    }
    return firstRecording != null && firstRecording === state.startedAt;
  }
  function recPanel(starting, note) {
    const first = firstUse(starting);
    // Round 146: "Recording for" and the company sit in the part that folds away, so Stop, the
    // time and Ask Rich keep their size and place, folded, sliding and open.
    var f = !starting && state.filing;
    panel("is-rec" + (first ? " has-first" : "") + (starting ? " is-starting" : "") + (note && !starting && !picking ? " has-note" : "") + (f && picking ? " has-pick" : ""),
      '<div class="fl-rec"><span class="fl-rec-dot" aria-hidden="true"></span>' +
      '<span class="fl-rec-fold">' + (f ? '<span class="fl-rec-lead"><span class="fl-rec-label">' + esc(recLabel()) + "</span> " + coButton("fl-rec-co", f) + "</span>"
        : '<span class="fl-rec-label">' + (starting ? "Starting…" : "Recording meeting") + "</span>") + "</span>" +
      '<button type="button" class="desk-btn fl-stop" data-act="finish">Finish meeting</button>' +
      (starting ? "" : '<span class="fl-rec-time" id="flTime">0:00</span>' +
        '<button type="button" class="desk-btn desk-btn--primary fl-ask" data-act="ask" aria-expanded="false">Ask Rich</button>') + '</div>' +
      (f && picking ? pickList(f) : note && !starting ? '<div class="fl-note-fold"><div><p class="fl-note">' + esc(note) + "</p></div></div>" : "") +
      (first ? '<div class="fl-first"><p>Recording and transcription happen on this Mac. To write your notes, RichOS sends the text of the transcript to your AI provider. It does the same with the passages Rich reads when you ask him about a call.</p><button type="button" class="desk-btn" data-act="first-ok">OK</button></div>' : "") +
      '<p class="fl-error" role="status" hidden></p>',
      starting ? "RichBrief: starting meeting notes" : "RichBrief: recording meeting" + (f ? ", " + f.button : ""));
  }

  function savedPanel() {
    const actions = [{label:state.ready ? "Open the notes" : "Open the call", act:"open-saved", primary:state.ready}];
    if (state.failed) actions.unshift({label:"Try again", act:"retry-saved", primary:true});
    actions.push({label:"Take Notes", act:"take-manual"});
    card("Recording saved", state.failed ? "The notes could not be finished." :
      state.ready ? "Notes ready." : "Notes being written…", actions, false);
    if (!state.ready && !state.failed) {
      const dot = document.createElement("span");
      dot.className = "cc-pulse";
      dot.setAttribute("aria-hidden", "true");
      fl.querySelector(".fl-sub").prepend(dot);
    }
  }

  function failurePanel() {
    const stopped = new Date(state.stoppedAt).toLocaleTimeString("en-US", {hour:"numeric", minute:"2-digit"});
    const seconds = Math.max(0, Math.floor((state.stoppedAt - state.startedAt) / 1000));
    const kept = !state.saved ? "No saved audio could be verified." : seconds < 1 ? "Less than a second was saved." :
      seconds % 60 ? "The first " + fmt(seconds) + " of audio was saved." :
      seconds === 60 ? "The first minute was saved." : "The first " + seconds / 60 + " minutes were saved.";
    panel("is-rec is-failed has-under",
      '<div class="fl-rec"><span class="fl-rec-dot" aria-hidden="true"></span>' +
      '<span class="fl-rec-fold"><span class="fl-rec-label">Not recording</span></span>' +
      '<button type="button" class="desk-btn fl-stop" data-act="finish">Finish meeting</button>' +
      '<span class="fl-rec-time">' + fmt(state.saved ? seconds : 0) + '</span>' +
      '<button type="button" class="desk-btn desk-btn--primary fl-ask" data-act="ask">Ask Rich</button></div>' +
      '<div class="fl-fail" role="alert"><svg class="rb-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 9v4"/><path d="M12 17h.01"/><path d="M10.3 3.9 2.4 17.5A2 2 0 0 0 4.1 20.5h15.8a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z"/></svg>' +
      '<div><b>Not recording.</b> Stopped at ' + esc(stopped) + ". " + esc(kept) + ' Nothing since then is being kept.</div>' +
      '<button type="button" class="desk-btn desk-btn--primary" data-act="retry">Try again</button></div>' +
      '<p class="fl-error" role="status" hidden></p>', "RichBrief: not recording");
  }

  // Only the CEO's press opens a keyboard-capable panel. The call and
  // company own the form, including any reply still being read.
  let question = null, recordingLabel = [];
  function hideQuestion() {
    if (!question) return;
    invoke("meeting_question_focus", {startedAt:question.startedAt, open:false});
    fl.querySelector(".fl-rec-fold")?.replaceChildren(...recordingLabel);
    question = null;
    fl.querySelector(".fl-askbox")?.remove();
    fl.classList.remove("has-question");
    fl.querySelector(".fl-ask")?.setAttribute("aria-expanded", "false");
    armFold(5000);
    report();
  }

  function transcriptCounts(c) {
    if (!c) return "Transcript counts unavailable. Number actually searched unknown.";
    const date = t => new Date(t).toLocaleDateString("en-US", {month:"short",day:"numeric",year:"numeric"});
    const dates = c.last ? (c.first === c.last ? date(c.last) : date(c.first) + " to " + date(c.last)) : "";
    return [c.company, dates, c.full.toLocaleString("en-US") + " transcripts available",
      c.partial + " partial or flagged", c.missing + " missing", c.incomplete && "List incomplete",
      "Number actually searched unknown", "Calls with no recording are not counted here."].filter(Boolean).join(" · ");
  }

  async function showReply(response, scope, result, chat, active) {
    const { answer, thread } = response;
    const plain = (answer || "").replace(/`(?:brief|meeting)-[^`]*(?:`|$)/g, "").replace(/\*\*/g, "").trim();
    const [lead,...rest] = plain.split(/\n\s*\n/);
    result.innerHTML = '<p class="rb-l1">' + esc(lead || "Open the chat to check Rich’s reply.") + '</p>' +
      '<p class="rb-cov">' + esc(transcriptCounts(response.coverage)) + '</p>' +
      '<details class="rb-more"><summary>More</summary><div>' + (rest.length ? '<p>' + esc(rest.join("\n\n")) + '</p>' : "") + chat + '</div></details>';
    const more = result.querySelector("details");
    more.ontoggle = report;
    report();
    const sources = Array.from((answer || "").matchAll(/`(?:brief|meeting)-source ([a-zA-Z0-9._:-]{1,160}) ([1-9]\d{0,6}) ((?:\d{1,2}:)?\d{2}:\d{2})`/g)).slice(0, 6);
    const passages = await Promise.all(sources.map(async ([,session,line,stamp]) => {
      const ref = {...scope,thread,citation:{session,line:Number(line),stamp}};
      try {
        const row = await tauri.core.invoke("meeting_question_passage", {...ref,open:false});
        return {ref,row};
      } catch { return null; }
    }));
    if (!active()) return;
    for (const [i,{ref,row}] of passages.filter(Boolean).sort((a,b) => b.row.startsAt - a.row.startsAt).entries()) {
      const card = document.createElement("div");
      card.className = "rb-pass";
      const date = new Date(row.startsAt).toLocaleDateString("en-US",{month:"short",day:"numeric"});
      const label = [row.title,row.speaker,ref.citation.stamp].filter(Boolean).join(" · ");
      card.innerHTML = '<button type="button" class="rb-src"><b>' + esc(date) + " ·</b><span>" + esc(label) +
        '</span><svg class="rb-go" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m9 18 6-6-6-6"/></svg></button>' +
        '<blockquote>“' + esc(row.words) + '”</blockquote>';
      if (row.partial) card.append("The meeting record is incomplete.");
      card.querySelector("button").onclick = () => {
        if (active()) tauri.core.invoke("meeting_question_passage", {...ref,open:true}).catch(panelError);
      };
      if (!i) result.insertBefore(card, result.querySelector(".rb-cov"));
      else more.querySelector("div").insertBefore(card, more.querySelector("button[data-act]"));
    }
    if (!rest.length && !chat && passages.filter(Boolean).length <= 1) more.remove();
    if (passages.includes(null)) panelError("Rich could not verify one or more sources for this answer.");
  }

  function showQuestion() {
    if (question) return hideQuestion();
    const current = question = { startedAt:state.startedAt, company:state.company };
    const fold = fl.querySelector(".fl-rec-fold");
    recordingLabel = [...fold.childNodes];
    fold.innerHTML = '<span class="fl-rec-label">Recording meeting</span>';
    openFold();
    fl.classList.add("has-question");
    fl.querySelector(".fl-ask").setAttribute("aria-expanded", "true");
    const box = document.createElement("div");
    box.className = "fl-askbox";
    box.innerHTML = '<form id="fl-askform"><input id="fl-q" type="text" autocomplete="off" placeholder="Ask Rich about your calls" aria-label="Ask Rich"><button type="submit" class="desk-btn desk-btn--primary">Ask</button></form>';
    fl.querySelector(".fl-error").before(box);
    const input = box.querySelector("input");
    input.focus();
    report();
    invoke("meeting_question_focus", {startedAt:current.startedAt, open:true}).then(() => {
      if (question === current) input.focus();
    });
    const submit = box.querySelector("button");
    box.querySelector("form").onsubmit = async event => {
      event.preventDefault();
      const text = input.value.trim();
      if (question !== current || !text || submit.disabled) return;
      if (!current.company) return panelError("Pick where this call goes first, then ask Rich.");
      fl.querySelector(".fl-error").hidden = true;
      box.querySelector(".fl-answer")?.remove();
      const result = document.createElement("div");
      result.className = "fl-answer tl-prose";
      result.innerHTML = '<p class="fl-wait" role="status"><span class="cc-pulse" aria-hidden="true"></span>One moment</p>';
      box.append(result);
      submit.disabled = true;
      input.value = "";
      const chat = '<button type="button" class="desk-btn" data-act="conversation">Open chat</button>';
      const slow = setTimeout(() => {
        if (question === current && result.querySelector(".fl-wait")) {
          result.insertAdjacentHTML("beforeend", chat);
        }
      }, 20000);
      try {
        const response = await tauri.core.invoke("meeting_question_send", {...current,text});
        if (question !== current) return;
        clearTimeout(slow);
        await showReply(response, current, result, chat, () => question === current);
      } catch (error) {
        if (question !== current) return;
        if (!input.value) input.value = text;
        result.remove();
        panelError(error);
      } finally {
        clearTimeout(slow);
        submit.disabled = false;
        report();
      }
    };
  }

  // ---- the recording's clock and fold ----
  function stopClock() { clearInterval(clock); clock = null; }
  function startClock(startedAt) {
    stopClock();
    var paint = function () { var t = document.getElementById("flTime"); if (t) t.textContent = fmt(Math.max(0, Math.floor((Date.now() - startedAt) / 1000))); };
    paint(); clock = setInterval(paint, 1000);
  }
  function stopFold() { clearTimeout(foldTimer); foldTimer = null; }
  function armFold(ms) {
    stopFold(); if (state.view !== "recording") return;
    foldTimer = setTimeout(function () {
      foldTimer = null;
      if (question || picking || state.warning || fl.classList.contains("has-first") || state.view !== "recording" || fl.matches(":hover") || fl.matches(":focus-within")) return;
      fl.classList.add("is-compact"); report();
    }, ms);
  }
  function openFold() { if (state.view !== "recording") return; stopFold(); if (fl.classList.contains("is-compact")) { fl.classList.remove("is-compact"); report(); } }
  fl.addEventListener("pointerenter", openFold);
  fl.addEventListener("pointerleave", function () { if (!fl.matches(":focus-within")) armFold(5000); });
  fl.addEventListener("focusin", openFold);
  fl.addEventListener("focusout", function (e) { if (!fl.contains(e.relatedTarget) && !fl.matches(":hover")) armFold(5000); });

  // ---- the voice bar ----
  // ---- the bar's level: the call's sound, smoothed as round 25.1's `vbStep` smooths it ----
  var meter = { want: 0, lvl: 0, ghost: 0, raf: 0 };
  /// rms (0..1, linear) to the column's 0..1: -50 dBFS and below rests, -10 dBFS fills it.
  function levelOf(rms) {
    if (!(rms > 0)) return 0;
    var db = 20 * Math.log10(rms);
    return Math.max(0, Math.min(1, (db + 50) / 40));
  }
  function meterStep() {
    var lvlEl = fl.querySelector(".fl-vb-lvl"), ghostEl = fl.querySelector(".fl-vb-ghost");
    if (!aside || !lvlEl) { meter.raf = 0; meter.lvl = meter.ghost = meter.want = 0; return; }
    meter.lvl += (meter.want - meter.lvl) * (meter.want > meter.lvl ? 0.38 : 0.11);
    meter.ghost += (Math.max(meter.want, meter.lvl) - meter.ghost) * (meter.want > meter.ghost ? 0.22 : 0.045);
    lvlEl.style.height = (6 + meter.lvl * 94).toFixed(1) + "%";
    ghostEl.style.height = (6 + meter.ghost * 94).toFixed(1) + "%";
    meter.raf = requestAnimationFrame(meterStep);
  }
  function level(payload) {
    if (!aside || !payload) return;
    meter.want = levelOf(Number(payload.rms));
    if (!meter.raf) meter.raf = requestAnimationFrame(meterStep);
  }

  function putAside() {
    if (fl.hidden || aside || state.view !== "prompt" && state.view !== "problem") return;
    hideEarlier();
    var r = fl.getBoundingClientRect();
    fl.style.width = r.width + "px"; fl.style.height = r.height + "px";
    fl.classList.add("is-folding"); void fl.offsetWidth;
    var vb = document.createElement("div");
    vb.className = "fl-vb";
    vb.innerHTML = '<button type="button" class="fl-vb-x" data-act="close" aria-label="Close this prompt for good" title="Close for good"><svg viewBox="0 0 8 8" aria-hidden="true"><path d="M1.6 1.6 6.4 6.4M6.4 1.6 1.6 6.4" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg></button>' +
      '<button type="button" class="fl-vb-main" data-act="back" aria-label="Meeting prompt, set aside. Bring it back"><i class="fl-vb-ghost"></i><i class="fl-vb-lvl"></i></button>' +
      '<span class="fl-vb-grip" aria-hidden="true" title="Drag to move"><i></i><i></i><i></i></span>';
    fl.appendChild(vb);
    aside = true;
    fl.setAttribute("aria-label", "RichBrief meeting prompt, set aside");
    fl.classList.add("is-bar");
    fl.style.width = "8px";
    var main = vb.querySelector(".fl-vb-main");
    main.addEventListener("pointerenter", function () { clearTimeout(hoverTimer); hoverTimer = setTimeout(function () { hoverTimer = null; bringBack(); }, 200); });
    main.addEventListener("pointerleave", function () { clearTimeout(hoverTimer); hoverTimer = null; });
    vb.querySelector(".fl-vb-grip").addEventListener("pointerdown", function (e) {
      if (e.button !== 0) return;
      e.preventDefault();
      invoke("meeting_panel_drag");   // the window itself moves; Rust reads where it went
    });
    report();
  }
  function bringBack() {
    if (!aside) return;
    clearTimeout(hoverTimer); hoverTimer = null;
    aside = false;
    fl.classList.remove("is-bar");
    fl.style.width = "var(--fl-w)";
    fl.setAttribute("aria-label", "RichBrief meeting prompt");
    var vb = fl.querySelector(".fl-vb");
    setTimeout(function () { fl.classList.remove("is-folding"); fl.style.width = ""; fl.style.height = ""; if (vb) vb.remove(); report(); }, 600);
    report();
  }

  // ---- what Rust says ----
  function panelError(why) {
    var line = fl.querySelector(".fl-error");
    if (!line) {
      line = document.createElement("p");
      line.className = "fl-error";
      line.setAttribute("role","status");
      fl.appendChild(line);
    }
    line.textContent = String(why);
    line.hidden = false;
    report();
  }
  function findingLine() {
    fl.querySelector(".fl-finding")?.remove();
    if (state.finding) {
      const line = document.createElement("div");
      line.className = "fl-finding";
      line.innerHTML = "RichBrief has a finding." + btns([
        { label:"Review finding", act:"review", primary:true }, { label:"Dismiss", act:"dismiss" }
      ]);
      fl.appendChild(line);
    }
    report();
  }
  // ---- the company question after a call (round 146) ----
  var doneTimer = null;
  function askCard(q) {
    var list = '<div class="fl-ask-list">' + q.options.map(function (o) {
      return '<button type="button" class="fl-ask-o' + (o.id === "none" ? " is-none" : "") + '" data-ans="' + esc(o.id) + '">' + icon(o.id) +
        "<span>" + esc(o.label) + (o.rec ? "<em>Rich recommends</em>" : "") + "</span></button>";
    }).join("") + "</div>";
    card(q.title, q.sub, [{ label: "Later", act: "later" }], false, list);
    var later = fl.querySelector('[data-act="later"]'); if (later) later.classList.add("fl-later");
  }
  function answered(q, view) {
    var c = view && view.calls && view.calls.find(function (x) { return x.id === q.call; });
    var where = c && c.company ? c.company.name : null;
    card(where ? "Filed under " + where + "." : "Kept as not a company call.", c && c.learned ? c.learned : null,
      [{ label: "Open the notes", act: "open-call", primary: true }, { label: "Close", act: "done" }], false);
    clearTimeout(doneTimer);
    doneTimer = setTimeout(function () { invoke("meeting_question_done"); }, 6000);   // it leaves by itself
  }
  // The prompt carries only a revision. Never put the line or its sources
  // in the panel until the user asks for the current invitation.
  let earlierRequest = 0, recheckAnswer = null;
  function changedPage() {
    hideEarlier();
    panelError("The invitation or earlier calls changed. Open Earlier calls again.");
  }
  function hideEarlier() {
    recheckAnswer = null;
    ++earlierRequest;
    fl.querySelector(".fl-page")?.remove();
    fl.querySelector(".fl-earlier")?.removeAttribute("aria-expanded");
  }
  function markEarlier() {
    const button = fl.querySelector(".fl-earlier");
    if (!button || !state.earlierMark) return;
    const dot = document.createElement("span");
    dot.className = "rb-mark";
    dot.setAttribute("aria-hidden", "true");
    button.append(dot);
    button.setAttribute("aria-label", "Earlier calls (one line ready)");
  }
  async function earlierPage(button) {
    const prompt = state.prompt, revision = state.earlierRevision ?? state.earlierMark;
    if (revision == null) return tauri.core.invoke("meeting_earlier", {prompt}).catch(panelError);
    fl.querySelector(".fl-error")?.setAttribute("hidden", "");
    const open = fl.querySelector(".fl-page");
    hideEarlier();
    if (open) return report();
    const ticket = earlierRequest;
    let page;
    try { page = await tauri.core.invoke("meeting_earlier", {prompt, revision}); }
    catch (e) { if (ticket === earlierRequest && button.isConnected) panelError(e); return; }
    if (!page || aside || ticket !== earlierRequest || !button.isConnected ||
        state.prompt !== prompt || (state.earlierRevision ?? state.earlierMark) !== revision) return;
    const date = at => new Date(at).toLocaleDateString("en-US", {month:"short",day:"numeric",year:"numeric"});
    const group = document.createElement("div");
    group.className = "fl-page";
    group.setAttribute("role","group");
    group.setAttribute("aria-label","Earlier calls");
    group.innerHTML = '<p class="fl-pp"><b></b></p><p class="fl-lead"></p><p class="fl-srcs"></p><div class="fl-page-foot"><button type="button" class="desk-btn" data-act="find-earlier">Find earlier calls</button></div>';
    const foot = group.querySelector(".fl-page-foot");
    const action = document.createElement("button");
    action.type = "button";
    action.className = "desk-btn";
    foot.prepend(action);
    const current = () => ticket === earlierRequest && group.isConnected && !aside;
    const intro = group.querySelector(".fl-pp");
    if (page.reason) {
      intro.remove();
      group.querySelector(".fl-srcs").remove();
      group.querySelector(".fl-lead").textContent = page.reason;
      action.textContent = "Ask Rich";
      foot.append(action);
      action.onclick = () => {
        if (current()) tauri.core.invoke("meeting_earlier", {prompt, revision, ask:true}).catch(panelError);
      };
    } else {
      intro.querySelector("b").textContent = (page.title || state.title) + ". ";
      intro.append(page.count + (page.count === 1 ? " earlier recording" : " earlier recordings") + ", last " + date(page.last) + ".");
      if (page.gaps?.length) intro.append(" Incomplete records: " + page.gaps.map(date).join(", ") + ".");
      group.querySelector(".fl-lead").textContent = page.line || "";
      if (!page.points?.length) group.querySelector(".fl-srcs").remove();
      action.textContent = "What might blindside me?";
      action.onclick = async () => {
        if (!current() || action.disabled) return;
        action.disabled = true;
        const result = document.createElement("div");
        result.className = "fl-answer tl-prose";
        result.innerHTML = '<p class="fl-wait" role="status"><span class="cc-pulse" aria-hidden="true"></span>One moment</p>';
        group.insertBefore(result, foot);
        const version = page.version;
        let refresh = 0;
        // Hide potentially stale details while checking. Keep the pending
        // request and never send a second question on a background refresh.
        recheckAnswer = async revision => {
          if (!current()) return;
          const sequence = ++refresh;
          group.hidden = true;
          let fresh;
          try { fresh = await tauri.core.invoke("meeting_earlier", {prompt, revision}); }
          catch (_) { /* No safe match. Explain below. */ }
          if (!current() || sequence !== refresh) return;
          if (!version || fresh?.version !== version) return changedPage();
          group.hidden = false;
          report();
        };
        report();
        try {
          const answer = await tauri.core.invoke("meeting_blindside", {prompt,version});
          if (!current()) return;
          await showReply(answer,{page:{prompt,version},company:answer.company},result,"",current);
          if (current()) action.remove();
        } catch (error) {
          if (!current()) return;
          hideEarlier();
          panelError(error);
        } finally { if (current()) report(); }
      };
    }
    for (const point of page.points || []) {
      const source = document.createElement("button");
      source.type = "button";
      source.className = "rb-src";
      source.innerHTML = "<b></b>";
      source.firstChild.textContent = date(point.at);
      source.append(" · " + point.title + " ›");
      source.onclick = () => {
        if (ticket === earlierRequest) invoke("meeting_open_call", {call:point.id});
      };
      group.querySelector(".fl-srcs").append(source);
    }
    button.setAttribute("aria-expanded","true");
    fl.querySelector(".fl-text").append(group);
    report();
  }
  function promptCard() {
    const actions = [{ label: "Take Notes", act: "take", primary: true }, { label: "Not this one", act: "aside" }];
    if (state.prompt) actions.push({ label: "Earlier calls", act: "earlier" });
    const time = state.startsAt && new Date(state.startsAt).toLocaleTimeString("en-US", {hour:"numeric", minute:"2-digit"});
    const title = time ? time + " · " + state.title : state.title;
    card(title, state.sub, actions, true, companyLine(state.filing));
    markEarlier();
  }
  function comparison() {
    if (!fl.classList.contains("is-compare")) {
      card("How should Rich handle your meetings?", "No choice is needed. You can change this in RichBrief settings.", [], false);
      fl.classList.add("is-compare");
      const close = document.createElement("button");
      close.type = "button";
      close.className = "rb-xbtn rb-close";
      close.setAttribute("aria-label","Close");
      close.innerHTML = '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="m6 6 12 12M6 18 18 6"/></svg>';
      close.onclick = () => invoke("meeting_close_comparison");
      const choices = document.createElement("div");
      choices.className = "rb-comparison";
      fl.append(close, choices);
    }
    const current = {"on-demand":"On demand", "quietly-proactive":"Quietly proactive"}[state.helpChoice] || "Proactive";
    fl.querySelector(".fl-sub").textContent = "Nothing to decide. " + current + " is in use. This is also in RichBrief’s settings.";
    window.RichBriefChoices(fl.querySelector(".rb-comparison"), state.helpChoice,
      level => tauri.core.invoke("meeting_set_help", {level}), state.automaticPreparation);
    report();
  }
  let countOpen = false;
  function missed() {
    const n = state.starts.length;
    const actions = [{act:"close-count",label:"Close"}];
    if (!countOpen) actions.unshift({act:"show-count",label:"Show",primary:true});
    const clock = new Intl.DateTimeFormat("en-US",{hour:"numeric",minute:"2-digit"});
    const extra = !countOpen ? "" : '<div class="fl-gaps">' + state.starts.map(start =>
      '<p><span>' + esc(clock.format(start)) + '</span><button type="button" class="desk-btn" data-purpose="' + start +
      '">On purpose</button></p>').join("") + '</div>';
    card(n + (n === 1 ? " call today has no notes." : " calls today have no notes."), null, actions, false, extra);
  }

  function render(next) {
    var prev = state; state = next || { view: "hidden" };
    if (state.warning) state.note = state.warning; // its own line, in the note's place
    if (question && (state.view !== "recording" || state.startedAt !== prev.startedAt ||
        prev.company !== state.company || !same(prev.filing, state.filing))) hideQuestion();
    if (state.view !== "recording") stopClock();
    if (prev.view !== state.view) picking = false;
    if (state.view !== "ask") clearTimeout(doneTimer);
    if (state.view !== "missed" || prev.number !== state.number) countOpen = false;
    switch (state.view) {
      case "missed":
        missed();
        break;
      case "comparison":
        comparison();
        break;
      case "prompt":
        if (prev.view === "prompt" && prev.number === state.number && prev.title === state.title && prev.startsAt === state.startsAt && prev.sub === state.sub && prev.finding === state.finding && same(prev.filing, state.filing) && prev.prompt === state.prompt) {
          // A completed local lookup must not take focus or unfold a set-aside prompt.
          if (prev.earlierMark !== state.earlierMark || prev.earlierRevision !== state.earlierRevision) {
            if (recheckAnswer) recheckAnswer(state.earlierRevision);
            else hideEarlier();
            const button = fl.querySelector(".fl-earlier");
            button?.querySelector(".rb-mark")?.remove();
            button?.removeAttribute("aria-label");
            markEarlier();
            report();
          }
          return;
        }
        const interrupted = prev.view === "prompt" && prev.prompt === state.prompt && recheckAnswer;
        hideEarlier();
        picking = false;
        promptCard();
        if (state.finding) findingLine();
        if (interrupted) changedPage();
        break;
      case "ask":
        if (prev.view === "ask" && same(prev.question, state.question)) return;
        askCard(state.question);
        break;
      case "finding":
        card("RichBrief has a finding.", null, [
          { label:"Review finding", act:"review", primary:true }, { label:"Dismiss", act:"dismiss" }
        ], false);
        break;
      case "starting":
        recPanel(true, null);
        break;
      case "recording":
        if (question && prev.note !== state.note) {
          fl.querySelector(".fl-note-fold")?.remove();
          if (state.note) fl.querySelector(".fl-askbox").insertAdjacentHTML("beforebegin",
            '<div class="fl-note-fold"><div><p class="fl-note">' + esc(state.note) + '</p></div></div>');
        } else if (prev.view !== "recording" || prev.note !== state.note || prev.startedAt !== state.startedAt || !same(prev.filing, state.filing)) {
          picking = false; recPanel(false, state.note); armFold(5000);
        }
        if (prev.finding !== state.finding || (!!state.finding !== !!fl.querySelector(".fl-finding"))) findingLine();
        startClock(state.startedAt);
        break;
      case "retained": {
        const when = new Date(state.stoppedAt).toLocaleTimeString("en-US",{hour:"numeric",minute:"2-digit"});
        const seconds = Math.floor((state.stoppedAt - state.startedAt) / 1000);
        const length = seconds % 60 ? fmt(seconds) : seconds / 60 + (seconds === 60 ? " minute" : " minutes");
        card("Recording failed at " + when, (seconds ? "Saved: the first " + length + "." : "Saved less than a second.") + " Nothing after that.",
          [{label:"Open what was saved", act:"open-saved",primary:true},{label:"Take Notes",act:"take-manual"}],false);
        break;
      }
      case "saved":
        if (prev.view !== "saved" || !same(prev,state)) savedPanel();
        break;
      case "failed":
        failurePanel();
        break;
      case "problem":
        card(state.title, state.sub, state.actions || [], false);
        break;
      default:
        stopFold(); aside = false;
        if (fl.hidden) return;
        fl.classList.add("leaving");
        setTimeout(function () { if (state.view === "hidden") { fl.hidden = true; fl.className = "fl"; fl.innerHTML = ""; fl.removeAttribute("style"); report(); } }, 360);
    }
  }

  function redraw() {
    if (state.view === "prompt") promptCard();
    else if (state.view === "recording") { recPanel(false, state.note); startClock(state.startedAt); }
    var current = fl.querySelector('.fl-pick-o[aria-selected="true"]'); if (current) current.focus();
  }
  fl.addEventListener("click", function (e) {
    const purpose = e.target.closest("[data-purpose]");
    if (purpose && state.view === "missed") {
      const number = state.number;
      purpose.disabled = true;
      return tauri.core.invoke("meeting_gap_private", {start:Number(purpose.dataset.purpose)}).catch(why => {
        if (state.view !== "missed" || state.number !== number) return;
        purpose.disabled = false;
        panelError(why);
      });
    }
    var pick = e.target.closest("[data-pick]");
    if (pick) {
      var f = state.filing; picking = false;
      if (!f) return;
      if (pick.dataset.pick === f.current) {
        redraw();
        if (!f.companies.some(c => c.id === f.current)) return;
      }
      invoke("meeting_call_company", { choice: pick.dataset.pick });
      return;
    }
    var ans = e.target.closest("[data-ans]");
    if (ans && state.view === "ask") {
      var q = state.question;
      fl.querySelectorAll(".fl-ask-o").forEach(function (x) { x.disabled = true; });
      if (tauri) tauri.core.invoke("call_filing_answer", { call: q.call, choice: ans.dataset.ans })
        .then(function (view) { answered(q, view); })
        .catch(function (why) { fl.querySelectorAll(".fl-ask-o").forEach(function (x) { x.disabled = false; }); panelError(why); });
      return;
    }
    var b = e.target.closest("[data-act]"); if (!b) return;
    var act = b.dataset.act;
    if (act === "first-ok") {
      firstRecording = null;
      fl.querySelector(".fl-first")?.remove();
      fl.classList.remove("has-first");
      report();
      armFold(5000);
      return;
    }
    if (act === "ask" && state.view === "recording") return showQuestion();
    if (act === "conversation") return tauri.core.invoke("meeting_answer",
      {answer:"ask", startedAt:state.startedAt}).catch(panelError);
    if (act === "pick") { hideQuestion(); picking = !picking; openFold(); redraw(); return; }
    if (act === "show-count") { countOpen = true; return missed(); }
    if (act === "close-count") return invoke("meeting_close_count", {number:state.number});
    if (act === "later" || act === "done") { clearTimeout(doneTimer); return invoke("meeting_question_done"); }
    if (act === "earlier") return earlierPage(b);
    if (act === "find-earlier") {
      return tauri?.core.invoke("meeting_earlier", {prompt:state.prompt}).catch(panelError);
    }
    if ((state.view === "saved" || state.view === "retained") && ["open-saved","retry-saved","take-manual"].includes(act)) {
      const receipt = state;
      const [cmd,args] = act === "open-saved" ? ["meeting_open_saved",{call:state.call}] :
        act === "retry-saved" ? ["meeting_retry_call",{call:state.call,company:state.company}] :
        ["meeting_start_or_stop",{intent:"start"}];
      b.disabled = true;
      return tauri?.core.invoke(cmd,args).catch(why => {
        if (receipt === state) panelError(why);
      }).finally(() => { b.disabled = false; });
    }
    if (act === "open-call") {
      clearTimeout(doneTimer);
      invoke("meeting_open_call", { call: state.question && state.question.call });
      return invoke("meeting_question_done");
    }
    if (act === "review" || act === "dismiss") {
      return tauri?.core.invoke("meeting_finding", {id:state.finding, dismiss:act === "dismiss"}).catch(panelError);
    }
    if (act === "finish" || act === "ask" || act === "retry" && state.view === "failed") {
      var error = fl.querySelector(".fl-error");
      error.hidden = true;
      // Finish names the recording on the panel: a repeated or late press is ignored by Rust
      // rather than finishing the next recording.
      if (tauri) tauri.core.invoke("meeting_answer", {
        answer: act, startedAt: state.startedAt || null,
      }).catch(function (why) {
        error.textContent = String(why); error.hidden = false; report();
      });
      return;
    }
    if (act === "aside") return putAside();
    if (act === "back") return bringBack();
    if (act === "close") return invoke("meeting_answer", { answer: "not-this-one" });
    invoke("meeting_answer", { answer: act });   // take, retry, settings, enable
  });
  // Escape or a press outside closes the list (round 146).
  document.addEventListener("pointerdown", function (e) {
    if (picking && !e.target.closest(".fl-pick") && !e.target.closest("[data-act='pick']")) { picking = false; redraw(); }
  });
  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && question) { hideQuestion(); return; }
    if (e.key === "Escape" && state.view === "comparison") return invoke("meeting_close_comparison");
    if (e.key === "Escape" && picking) { picking = false; redraw(); return; }
    // Escape does what Not this one does (round 25.1): the bar, never a dismissal.
    if (e.key === "Escape" && fl.contains(document.activeElement)) putAside();
  });

  if (tauri && tauri.event) {
    tauri.event.listen("meeting-panel", function (e) { render(e.payload); });
    tauri.event.listen("meeting-panel-error", function (e) {
      panelError(e.payload);
    });
    tauri.event.listen("meeting-level", function (e) { level(e.payload); });
    invoke("meeting_panel_state").then(function (s) { if (s) render(s); });
  }
  return { render: render, putAside: putAside, bringBack: bringBack, levelOf: levelOf };
})();
