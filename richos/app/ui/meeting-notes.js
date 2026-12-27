"use strict";
// MEETING NOTES IN THE MAIN WINDOW (Granola PRD V4; round 25, approved with round 25.1:
// richos-hq design/mockups/rounds/round-25/ and round-25.1/, "the Granola PRD with round-25.1 is
// a go", the CEO, 2026-10-13).
//
// - SETTINGS, two rows under the Codex row: "Start meeting notes" (the full-row action shape with
//   a microphone glyph; while a recording runs it reads "Stop meeting notes" with
//   "Recording · 0:42" under it) and "Pause meeting prompts" (a switch). Pausing never touches a
//   running recording.
// - THE PAUSED CHIP in the stage header, "Meeting prompts paused · Resume", wherever the user is,
//   until Resume or the switch.
// - Processing belongs to RichBrief. Leave the conversation in place.
//
// Every word is the round's; every fact is the app's (`meeting_state`, the `meeting-state`
// event, src-tauri/src/meetings.rs). A build without meeting notes answers available: false and
// nothing here appears.
(function () {
  const bridge = window.RichBridge;
  if (!bridge) return;

  const MIC = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M19 10v1a7 7 0 0 1-14 0v-1"/><path d="M12 18v4"/></svg>';
  const ROWS =
    '<button class="bugbtn" id="mn-start" type="button" role="menuitem">' + MIC +
      '<span class="set-row-text"><span class="set-name" id="mn-start-name">Start meeting notes</span>' +
      '<span class="set-row-state" id="mn-start-state" hidden></span></span>' +
    '</button>' +
    '<div class="set-row" id="mn-pause-row">' +
      '<span class="set-name" id="mn-pause-label">Pause meeting prompts</span>' +
      '<button class="sw" id="mn-pause" type="button" role="switch" aria-checked="false" aria-labelledby="mn-pause-label"></button>' +
    '</div>' +
    '<div class="set-rule" role="presentation"></div>';

  let st = null; // meeting_state: { available, paused, recording, startedAt, processing }
  let root = null;
  let registered = false;
  let ticker = null;
  const retrying = new Set();
  const $ = id => document.getElementById(id);
  const page = $("brief-page");
  const icon = $("nr-brief");
  let pending = null, changingCalendar = false;

  function pageStatus(text) {
    const status = $("bp-status");
    status.textContent = text;
    status.hidden = !text;
  }

  async function runPageAction(command, args, progress) {
    if (pending) return;
    pending = progress;
    paint();
    try {
      const state = await bridge.invoke(command, args);
      if (state) apply(state);
      pending = null;
      paint();
    } catch (error) {
      pending = null;
      paint();
      pageStatus(String(error));
    }
  }

  async function call(cmd, args) {
    try { return await bridge.invoke(cmd, args || {}); }
    catch (e) { console.warn("[meeting-notes] " + cmd + ": " + e); return null; }
  }

  /** "0:42", "12:05", "1:02:09". */
  function clock(secs) {
    const s = Math.max(0, Math.floor(secs));
    const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
    const two = n => (n < 10 ? "0" : "") + n;
    return h ? h + ":" + two(m) + ":" + two(r) : m + ":" + two(r);
  }

  const audioBusy = v => !!(v?.audioBusy || v?.recording);
  /** Start meeting notes, or Finish meeting for the recording shown (`meeting_start_or_stop`). */
  const startOrFinish = () => st?.recording ? { intent: "finish", startedAt: st.startedAt || null } : { intent: "start" };
  function apply(v) {
    if (!v) return;
    const changed = audioBusy(st) !== audioBusy(v);
    if (v.appleCalendarPermission) applePermission = v.appleCalendarPermission;
    else if (v.calendarVendor === "apple" && !v.calendarOff && !v.calendarRecovery?.length && v.calendarConnect?.stage === "idle") applePermission = "full";
    if (v.calendarConnect?.reopened && !st?.calendarConnect?.reopened) privacyStep = null;
    st = v;
    if (v.returnToCalendar && page) {
      // Let the shell restore its last thread before navigating back to
      // the permission handoff. Never hold up ordinary launches.
      const show = async () => {
        await initialized;
        if (window.RichHome?.isOpen()) window.RichHome.hide("calendar");
        returnToCalendar();
      };
      if (document.readyState === "loading") window.addEventListener("DOMContentLoaded",show,{once:true});
      else show();
    }
    if (v.review) openFinding(v.review);
    else refreshChecks();
    if (v.recording) window.RichOutput?.stopMeetingClip?.();
    if (changed) for (const card of document.querySelectorAll(".rb-source")) card.refresh?.();
    window.RichMeetingScope?.(v).catch(() => pageStatus("The meeting chat could not open. Try Ask Rich again."));
    if (st.available && !registered && window.RichSettings && window.RichSettings.registerMeetingNotes) {
      registered = true;
      window.RichSettings.registerMeetingNotes({ render, onOpen: read });
    }
    paint();
  }
  async function read() { apply(await call("meeting_state")); }

  function render(container) {
    root = container;
    root.innerHTML = ROWS;
    root.querySelector("#mn-start").addEventListener("click", async () => {
      // The press does what the row said when it was pressed; a second press after that changes
      // nothing in Rust (no unasked recording, no finishing the next one).
      const press = startOrFinish();
      if (press.intent === "start") press.chat = window.RichBriefRecordingChat();
      if (window.RichSettings && window.RichSettings.close) window.RichSettings.close();
      apply(await call("meeting_start_or_stop", press));
    });
    root.querySelector("#mn-pause").addEventListener("click", async () => {
      apply(await call("meeting_set_paused", { paused: !(st && st.paused) }));
    });
    paint();
  }

  function paintRows() {
    if (!root || !root.querySelector("#mn-start")) return;
    const rec = !!(st && st.recording);
    root.querySelector("#mn-start-name").textContent = rec ? "Stop meeting notes" : "Start meeting notes";
    root.querySelector("#mn-start").classList.toggle("is-rec", rec);
    const line = root.querySelector("#mn-start-state");
    line.hidden = !rec;
    line.textContent = !rec ? "" : st.startedAt ? "Recording · " + clock((Date.now() - st.startedAt) / 1000) : "Starting…";
    root.querySelector("#mn-pause").setAttribute("aria-checked", String(!!(st && st.paused)));
  }

  function paintClock() {
    paintRows();
    if (page && st?.recording) {
      $("bp-live-t").textContent = st.startedAt
        ? "Recording · " + clock((Date.now() - st.startedAt) / 1000)
        : "Starting…";
    }
  }

  let calendarReturn;
  let calendarPick, calendarAttempt, calendarNotice, calendarExpired, applePermission, privacyStep;
  function calendarIcon(parent, kind) {
    const svg = $("bp-calendar-l").firstElementChild.cloneNode(false);
    const paths = {
      lock:["M8 11V7a4 4 0 0 1 8 0v4","M6 11h12a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2Z"],
      read:["M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z"],
      manage:["M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z","m15 5 4 4"],
      check:["M20 6 9 17l-5-5"], go:["m9 18 6-6-6-6"]
    };
    for (const d of paths[kind]) {
      const path = document.createElementNS(svg.namespaceURI,"path");
      path.setAttribute("d",d);
      svg.append(path);
    }
    if (kind === "read") {
      const eye = document.createElementNS(svg.namespaceURI,"circle");
      for (const [k,v] of Object.entries({cx:12,cy:12,r:3})) eye.setAttribute(k,v);
      svg.append(eye);
    }
    if (kind === "go") svg.classList.add("rb-go");
    parent.append(svg);
  }
  const disconnectNotice = "Disconnect removes downloaded events from this Mac and keeps your permission, notes and recordings.";
  const accessLabel = edit => edit ? "Read and manage events" : "Read only";

  const CAL_SRC_LINE = {
    google: "Gmail or Google Workspace. You sign in to Google in your browser.",
    microsoft: "Work, school or personal, also if you use Outlook only in a browser. You sign in to Microsoft in your browser.",
    apple: "The calendars already in Calendar on this Mac, from any account. macOS asks first. No browser.",
  };
  const CAL_NOTICE = {
    google: ["your primary and shared calendars, private events included: titles, times, locations, descriptions, guests and links.", "go to Google, which can notify guests."],
    microsoft: ["your Outlook calendars and the ones shared with you, private events included: titles, times, locations, descriptions, guests and links.", "go to Microsoft, which can notify guests."],
    apple: ["the calendars in Calendar on this Mac, from every account set up there, private events included: titles, times, locations, descriptions, guests and links.", "are saved in Calendar on this Mac. It syncs them to each calendar’s account, which can notify guests."],
  };
  const sources = {
    google:{name:"Google Calendar", who:"Google", where:"your primary calendar"},
    microsoft:{name:"Microsoft Outlook", who:"Microsoft", where:"your main Outlook calendar"},
    apple:{name:"Apple Calendar", who:"macOS", where:"Calendar on this Mac"},
  };
  const activeSource = () => st?.calendarVendor || "google";

  // A saved grant may keep syncing or be narrowed locally even when this
  // build cannot request new consent. Workspace has its own reconnect flow.
  const canAuthorize = key => key === "apple" || st?.calendarSetup?.[key] === true;
  const testingGoogle = key => key === "google" && st?.calendarSetup?.googleTesting;
  const savedSource = key => st?.calendarManaged && st.calendarOff && st.calendarAccounts?.length &&
    activeSource() === key && st.calendarConnect?.stage !== "expired" && !st.calendarRecovery?.length;
  const unavailableSource = key => key === "google" ?
    "Direct connection is unavailable. If your Google account is in Calendar on this Mac, choose Apple Calendar." :
    "Direct connection is unavailable. If your Outlook account is in Calendar on this Mac, choose Apple Calendar.";

  function sourceChoices(parent, current, connected) {
    const selected = calendarPick.source;
    const ask = part(parent,"div","","rb-cal-ask rb-cal-src" + (selected ? " is-folded" : ""));
    ask.tabIndex = -1;
    ask.setAttribute("role","group");
    ask.setAttribute("aria-labelledby","rb-cal-sq");
    const head = part(ask,"p","","rb-cal-qrow");
    part(head,"b","Which calendar should Rich use?").id = "rb-cal-sq";
    if (!selected) part(head,"small","Choose one to continue","rb-pill is-tint").id = "rb-cal-need";
    const list = selected ? part(head,"span","","rb-cal-chips") : part(ask,"div","","rb-cal-srcs");
    for (const [key,source] of Object.entries(sources)) {
      const cur = connected && activeSource() === key;
      const saved = savedSource(key) && !canAuthorize(key);
      const unavailable = !canAuthorize(key) && !saved;
      const fixed = (cur && key === "apple") || unavailable;
      if (selected && unavailable && !cur) continue;
      const card = part(list,fixed ? (selected ? "span" : "div") : "button","",selected
        ? "rb-chip rb-cal-chip" + (fixed ? " is-cur" : selected === key ? " on" : "")
        : "rb-choice rb-cal-source" + (cur ? " is-current" : ""));
      if (cur) card.setAttribute("aria-current","true");
      if (unavailable && !cur) {
        card.setAttribute("role","group");
        card.setAttribute("aria-disabled","true");
      }
      if (!fixed) {
        card.type = "button";
        card.dataset.action = "source";
        card.dataset.src = key;
        card.setAttribute("aria-pressed",String(selected === key));
      }
      if (selected) {
        if (selected === key) calendarIcon(card,"check");
        card.append(source.name + (cur ? " · Current" : ""));
        continue;
      }
      const label = part(card,"span","","rb-choice-h");
      part(label,"strong",source.name);
      if (cur) {
        const mark = part(label,"small","","rb-pill is-yours rb-cal-cur");
        calendarIcon(mark,"check");
        mark.append("Current");
      }
      if (unavailable || saved) {
        part(card,"span",cur ? "Connected. New sign-ins aren’t available in this version." :
          saved ? "Use your saved permission for " + current + ". New sign-ins aren’t available in this version." :
          unavailableSource(key),"rb-choice-p");
        if (cur) part(card,"span","Rich uses this now","rb-choice-go is-note");
        continue;
      }
      if (testingGoogle(key)) part(label,"small","Testing","rb-pill is-tint");
      if (!fixed) {
        const dot = part(label,"span","","rb-cal-dot");
        dot.setAttribute("aria-hidden","true");
        calendarIcon(dot,"check");
      }
      part(card,"span",!cur ? CAL_SRC_LINE[key] : fixed ? "In use: " + current + "." :
        "In use: " + current + ". Choose it to use another " + source.who + " account.","rb-choice-p");
      if (fixed) {
        const go = part(card,"span","","rb-choice-go is-note");
        calendarIcon(go,"check");
        go.append("Rich uses this now");
      }
    }
    if (selected) return;
    ask.setAttribute("aria-describedby","rb-cal-also");
    const also = part(ask,"p","","rb-cal-also");
    also.id = "rb-cal-also";
    if (!canAuthorize("google") || !canAuthorize("microsoft")) {
      if (canAuthorize("microsoft")) part(also,"strong","With Outlook, Rich can invite guests directly. ");
      if (canAuthorize("google")) part(also,"strong","With Google Calendar, Rich can invite guests directly. ");
      also.append("With Apple Calendar, you finish inviting guests in Calendar on this Mac.");
      ask.focus({preventScroll:true});
      return;
    }
    part(also,"strong","Your Google or Outlook account may also be in Calendar on this Mac.");
    also.append(" Pick one way in. Directly, Rich can invite guests and Google or Microsoft confirms each change. Through Apple Calendar, changes are saved on this Mac and Calendar syncs them. Either way, each meeting prompts you once.");
    ask.focus({preventScroll:true});
  }

  function choiceFooter(parent, kind, text) {
    const footer = part(parent,"p","","rb-cal-foot"), line = part(footer,"span","");
    part(line,"strong",kind === "connect" ? "Nothing is connected until you choose." : "Nothing changes until you choose.");
    line.append(" " + text);
    const back = part(footer,"button","Back","desk-btn");
    back.type = "button";
    back.dataset.action = "back";
    back.setAttribute("aria-keyshortcuts","Escape");
  }

  function askCalendar(parent, kind, current, connected, granted) {
    const access = kind === "access", choose = kind === "connect" || kind === "change";
    const src = choose ? calendarPick.source : activeSource();
    if (choose) sourceChoices(parent,current,connected);
    if (!src) return choiceFooter(parent,kind,"Choose a calendar, then what Rich can do with it.");
    const apple = src === "apple", {who,where} = sources[src];
    const mac = applePermission || (access ? "full" : "notyet");
    const saved = kind === "connect" && !apple && st.calendarOff && st.calendarManaged && current && activeSource() === src;
    connected = connected && activeSource() === src;
    const ask = part(parent,"div","","rb-cal-ask");
    ask.tabIndex = -1;
    ask.setAttribute("role","group");
    ask.setAttribute("aria-labelledby","rb-cal-q");
    ask.setAttribute("aria-describedby","rb-cal-need rb-cal-notice" + (apple ? " rb-cal-os" : ""));
    const head = part(ask,"p","","rb-cal-qrow");
    part(head,"b",access ? "Change what Rich can do with " + (apple ? where : current) : "What can Rich do with your calendar?").id = "rb-cal-q";
    part(head,"small",access ? "Choose to change it" : "Choose one to continue","rb-pill is-tint").id = "rb-cal-need";
    // Both a new grant and a choice covered by an existing grant start here.
    const notice = part(ask,"div","","rb-cal-notice");
    notice.id = "rb-cal-notice";
    const heading = part(notice,"p","","rb-cal-notice-h");
    part(heading,"b","What RichBrief does with your calendar data").id = "rb-cal-notice-h";
    const policy = part(heading,"a","RichBrief privacy policy","rb-link");
    const target = "richos.ceo/richbrief/privacy";
    policy.href = "https://" + target;
    policy.title = target;
    policy.tabIndex = 0;
    policy.onclick = e => {
      e.preventDefault();
      bridge.invoke("open_external",{target}).catch(() => window.RichSettings?.toast?.("Open " + target + " in your browser."));
    };
    if (testingGoogle(src) && !(access && granted)) {
      part(notice,"p","Google Calendar is available for testing. Google may show an unverified app warning.","rb-cal-also");
    }
    const facts = part(notice,"dl","");
    for (const [label,text] of [
      ["Reads",CAL_NOTICE[src][0]],
      ["Keeps","events on this Mac until you disconnect. " + disconnectNotice],
      ["Uses","it to prepare you for calls, name meetings in call prompts and handle your calendar requests."],
      ["Sends","relevant details to the AI provider RichOS is set up to use, when needed. With Read and manage events, changes you approve " + CAL_NOTICE[src][1]],
    ]) {
      const row = part(facts,"div","");
      part(row,"dt",label);
      part(row,"dd",text);
    }
    const picks = part(ask,"div","","rb-cal-picks");
    for (const level of ["read","manage"]) {
      const edit = level === "manage", active = connected && !!st.calendarCanEdit === edit;
      if (edit && !granted && !canAuthorize(src)) continue;
      const note = access && active;
      const card = part(picks,note ? "div" : "button","","rb-choice rb-cal-pick" + (active ? " is-current" : ""));
      if (!note) {
        card.type = "button";
        card.dataset.action = kind + "-" + level;
        card.dataset.access = level;
      }
      const h = part(card,"span","","rb-choice-h");
      calendarIcon(h,level);
      part(h,"strong",accessLabel(edit));
      if (active) {
        card.setAttribute("aria-current","true");
        const mark = part(h,"small","","rb-pill is-yours rb-cal-cur");
        calendarIcon(mark,"check");
        mark.append("Current");
      }
      part(card,"span",edit
        ? "Rich prepares for your calls. He can also create, move, edit or cancel events " + (apple ? "in Calendar on this Mac, new ones on your default calendar" : "on " + where) + ". He asks you to approve each change first."
        : "Rich prepares for your calls. Your calendar never changes.","rb-choice-p");
      const go = part(card,"span","","rb-choice-go rb-cal-pick-go" + (note ? " is-note" : ""));
      if (note) {
        calendarIcon(go,"check");
        go.append("Rich uses this now");
      } else {
        const covered = apple || !edit || granted;
        const macLabel = apple && !access && mac !== "notyet" ? (mac === "full" ? "Check and connect" : "Turn on in System Settings") : null;
        part(go,"span",macLabel || (saved && covered ? "Check and reconnect" : access && covered ? "Switch now" : "Continue in " + who),"rb-link");
        calendarIcon(go,"go");
      }
    }
    if (apple) {
      const os = part(ask,"p","","rb-cal-os");
      os.id = "rb-cal-os";
      calendarIcon(os,"lock");
      const words = part(os,"span","");
      part(words,"strong",mac === "full" ? "macOS already gives RichOS full access to your calendars." :
        mac === "notyet" ? "macOS asks to give RichOS full access to your calendars, whichever you choose." :
        "Calendar access for RichOS is " + (mac === "addonly" ? "set to Add Only" : "off") + " in macOS. macOS asks only once. Choosing shows you where to turn on Full Access, which macOS needs even for reading. Then you quit and reopen RichOS.");
      words.append(" macOS has no read-only option for apps. With Read only, RichOS itself keeps Rich from adding, changing or deleting events.");
    }
    choiceFooter(ask,kind,apple ? (access ? "The switch takes effect at once." : mac === "full" ? "macOS already allows it, so nothing else opens." :
      mac === "notyet" ? "macOS asks once, in its own window. Nothing opens in your browser." : "Nothing opens in your browser.")
      : saved && !canAuthorize(src) ? "Rich checks the saved permission on this Mac."
      : saved ? "A saved permission for " + current + " that matches your choice is checked here, without " + who + ". Otherwise " + who + " opens once in your browser."
      : access ? granted ? who + " already allows both, so the switch takes effect at once, without " + who + "." : who + " opens once in your browser for " + current + ". The account doesn’t change."
      : kind === "change" ? who + " opens once in your browser, where you choose the account."
      : src === "microsoft" && kind === "connect" ? "Microsoft opens once in your browser. A work account may need an admin’s approval there."
      : who + " opens once in your browser.");
    ask.focus({preventScroll:true});
  }

  function paintCalendar() {
    const c = st?.calendarConnect || {}, stage = c.stage || "idle";
    const row = $("bp-calendar-row"), status = $("bp-calendar-status");
    const primary = $("bp-calendar"), secondary = $("bp-calendar-other");
    const recovery = st?.calendarRecovery || [];
    const current = (st?.calendarAccounts || []).join(", ");
    if (stage === "idle" && current && !st.calendarOff && calendarAttempt && !changingCalendar) calendarExpired = false;
    const connected = !!current && !st.calendarOff && !recovery.length && (c.changing || stage !== "expired") && !calendarExpired;
    const managed = !!st?.calendarManaged, granted = st?.calendarEditGranted || st?.calendarCanEdit;
    const access = calendarAttempt?.kind === "access", change = c.changing && connected;
    const vendor = (stage !== "idle" && c.vendor) || calendarAttempt?.vendor || activeSource();
    const source = sources[vendor];
    const apple = vendor === "apple", outlook = vendor === "microsoft";
    const busy = ["opening","waiting","checking"].includes(stage);
    if (busy) calendarPick = null;
    // A later background refresh cannot complete a failed browser attempt.
    if (!busy && stage !== "idle" && calendarAttempt?.resume) calendarAttempt.resume = null;
    if (stage === "idle" && calendarAttempt && !changingCalendar && !st?.calendarOff && current) {
      calendarExpired = false;
      calendarNotice = calendarAttempt.edit && !st.calendarCanEdit ? "partial" :
        access ? (st.calendarCanEdit ? "widened" : "narrowed") : "";
      if (calendarNotice === "narrowed") window.RichSettings?.toast?.(apple ?
        "Rich no longer changes events. macOS still lists Full Access for RichOS; RichOS keeps Rich to reading." : outlook ?
        "Rich no longer changes events. Microsoft still lists the permission to change them until you remove it in your Microsoft account." :
        "Rich no longer changes events. Google still lists the editing permission until you remove it in your Google Account.");
      const attempt = calendarAttempt;
      calendarAttempt = null;
      const resume = calendarReturn;
      calendarReturn = null;
      if (resume && attempt.resume === resume && connected && attempt.vendor === activeSource() &&
          !page.hidden && !$("cc-preferences").hidden) resume(!!st.calendarCanEdit);
    }
    const kind = calendarPick?.kind;
    const key = JSON.stringify([current,connected,managed,granted,st?.calendarSetup,calendarPick?.source,applePermission,privacyStep,st?.calendarVendor,st?.calendarCanEdit,c,kind,calendarNotice,calendarExpired,recovery]);
    if (row.calendarKey === key) return;
    const focused = row.contains(document.activeElement);
    row.revealCalendar = focused || row.classList.contains("is-back") || row.calendarBusy || !!kind;
    row.calendarBusy = busy;
    row.calendarKey = key;
    $("bp-choices").dataset.calendar = connected ? "on" : "off";
    const group = $("bp-calendar-actions");
    let changeAccess = $("bp-calendar-access");
    if (!changeAccess) {
      changeAccess = part(group,"button","Change access","rb-cal-chg");
      changeAccess.type = "button";
      changeAccess.id = "bp-calendar-access";
      changeAccess.dataset.action = "access";
    }
    for (const node of row.querySelectorAll(".rb-cal-ask,.rb-cal-foot")) node.remove();
    row.querySelector(".rb-cal-acc")?.remove();
    row.classList.toggle("is-choose",!!kind);
    row.classList.remove("is-stack");
    const label = $("bp-calendar-l");
    label.replaceChildren(label.firstElementChild, current && !st.calendarOff ? sources[activeSource()].name : "Calendar");
    if (connected) {
      const pill = part($("bp-calendar-l"),"small","","rb-pill is-tint rb-cal-acc");
      calendarIcon(pill,st.calendarCanEdit ? "manage" : "read");
      pill.append(accessLabel(st.calendarCanEdit));
    }
    const on = "Connected: " + current + ". Rich prepares from your invitations.";
    const off = st?.calendarReselectApple ? "After this update, choose your Apple calendar once more to reconnect it." :
      "Not connected. Take Notes still works on any call. Rich cannot prepare and a prompt carries no title.";
    status.replaceChildren();
    if (kind) {
      group.hidden = true;
      status.textContent = kind === "change" ? on + " Rich keeps using it until a new account is checked." :
        kind === "access" ? on + " Rich keeps the current permission until the new one is checked." :
        kind === "reconnect" ? "Access for " + current + " has expired." : "Not connected.";
      askCalendar(status.parentElement,kind,current,connected,granted);
      return;
    }
    let main = connected ? ["Disconnect","disconnect"] : ["Connect calendar","connect"];
    let other = connected ? ["Change calendar","change"] : null;
    let lead = "", text = connected ? on : off, warning = false;
    const same = access ? "access didn’t change." : "the account didn’t change.";
    const keep = !change ? "" : access ? " Until then Rich keeps " + accessLabel(st.calendarCanEdit) + "." :
      " Until the new account is checked, Rich keeps using " + current + " and only its invitations.";
    const account = c.account ? " for " + c.account : "";
    const wanted = accessLabel(c.manage ?? calendarAttempt?.edit);
    const revoked = apple && !change && !st?.calendarOff && !!current && activeSource() === "apple";
    const expired = calendarExpired || (stage === "expired" && !change) || (!st?.calendarOff && recovery.length);
    const retry = (action, label = "Try again") => {
      main = [label,action];
      other = change ? ["Disconnect","disconnect"] : null;
      warning = true;
    };
    if (busy) {
      main = stage === "checking" ? null : ["Cancel","cancel"];
      other = null;
      if (apple) {
        main = null;
        if (c.reopened) {
          lead = "RichOS reopened. " + (revoked ? "Reading Calendar on this Mac again…" :
            (c.changing ? "Switching to" : "Connecting") + " Apple Calendar with " + wanted + ", as you chose.");
          text = revoked ? "" : "Reading the calendars in Calendar on this Mac…" + keep.replace("new account","new calendar");
        } else text = stage === "checking" ? "Checking your calendar…" : "Allow Full Access in the macOS window.";
      } else if (stage === "opening") text = "Opening your browser…" + keep;
      else if (stage === "checking") text = access ? "Checking the new permission for " + current + "…" + keep :
        change ? (account ? "Checking the calendar" + account + "…" : "Checking your calendar…") + keep.replace("the new account is checked","it is checked") : "Checking your calendar…";
      else {
        lead = "Finish in your browser.";
        if (outlook) {
          const asks = "you to accept that RichBrief reads your calendars and the ones shared with you" +
            (c.manage ? " and changes them" : "") + ": no email, no files." +
            (c.manage ? " Rich changes events only on your main Outlook calendar, after you approve." : "");
          text = access ? "If Microsoft asks for an account, choose " + current + ". Microsoft then asks " + asks + keep :
            change ? "Sign in with the account Rich should use. Microsoft then asks " + asks + keep :
            "Microsoft asks you to sign in, then asks " + asks + " A work account may need an admin’s approval first.";
        } else {
        const asks = c.manage ? "for permission to read all calendars on it and to “See, create, change and delete events on Google Calendars that you own”: no email, no files. Rich changes events only on your primary calendar, after you approve." :
          "for permission to read all calendars on it: no changes to events, no email, no files.";
        text = (access ? "If Google asks for an account, choose " + current + ". Google then asks " :
          change ? "Choose the account Rich should use. Google then asks " : "Google asks which account to use, then ") +
          asks + keep + (change || c.manage ? "" : " Rich needs to read your invitations to prepare for your calls.");
        }
      }
    } else if (apple && (stage === "denied" || (expired && ["off","addonly"].includes(applePermission)))) {
      const add = applePermission === "addonly";
      const offText = add ? "set to Add Only" : "off";
      const still = "Rich can’t prepare your calls until Full Access is back. Take Notes still works.";
      const switchFailed = "the calendar didn’t change.";
      retry("privacy","Open Privacy settings");
      other = revoked ? ["Disconnect","disconnect"] : change ? ["Change calendar","change"] : ["Choose another calendar","connect"];
      warning = !privacyStep && (!change || c.reopened);
      if (privacyStep === "settings") {
        lead = "Finish in System Settings.";
        text = (revoked ? "Turn RichOS back on" : "Turn on RichOS") + " under Calendars. macOS then asks to quit RichOS: choose Quit & Reopen. " +
          (revoked ? "RichBrief reads Calendar on this Mac again when RichOS opens." : "RichBrief keeps your choice (Apple Calendar with " + wanted +
            (change ? ") and switches once RichOS opens again and has read it. " + on : ") and finishes connecting when RichOS opens again."));
      } else if (privacyStep === "reopen") {
        lead = "Quit and reopen RichOS to " + (revoked ? "read Calendar again." : change ? "switch to Apple Calendar." : "finish connecting Apple Calendar.");
        text = "macOS gives RichOS calendar access only after RichOS is quit and opened again. If you turned " +
          (revoked ? "Full Access back on" : "on Full Access") + ", press Command-Q, then open RichOS. " +
          (revoked ? "Until then Rich can’t prepare your calls. Take Notes still works." :
            "RichBrief then " + (change ? "switches to" : "connects") + " Apple Calendar with " + wanted + " by itself. " +
            (change ? on : "If you haven’t yet, open Privacy settings first."));
      } else if (c.reopened) {
        lead = revoked ? "RichOS reopened, but calendar access for RichOS is still off in macOS." :
          "RichOS reopened, but macOS still doesn’t give it calendar access, so " + (change ? switchFailed : "nothing was connected.");
        text = revoked ? still : change ? "Turn on Full Access for RichOS in System Settings, then quit and reopen RichOS once more. " + on :
          "Calendar access for RichOS is " + offText + " in System Settings. Turn on Full Access under Privacy & Security, then Calendars, then quit and reopen RichOS once more.";
      } else if (revoked) {
        lead = add ? "macOS now lets RichOS add events only, so Rich can’t read your calendars." : "Calendar access for RichOS was turned off in macOS.";
        text = add ? still : "Rich can’t prepare your calls until it’s back on. Take Notes still works.";
      } else {
        const refused = calendarAttempt?.asked;
        lead = refused ? (change ? "macOS didn’t allow calendar access, so " + switchFailed : "macOS calendar access wasn’t allowed, so nothing was connected.") :
          add && !change ? "macOS lets RichOS add events only, so it can’t read your calendars and nothing was connected." :
          "Calendar access for RichOS is " + offText + " in macOS, so " + (change ? switchFailed : "nothing was connected.");
        text = (change ? "To switch anyway, turn" : add ? "Turn" : "macOS asks only once. Turn") +
          " on Full Access for RichOS in System Settings, under Privacy & Security, then Calendars. macOS then asks to quit and reopen RichOS: choose Quit & Reopen. " +
          (change ? "RichBrief then switches by itself. " + on : "After it opens, RichBrief finishes connecting with your choice.");
      }
    } else if (apple && stage === "failed" && c.reopened && !revoked && applePermission === "full") {
      lead = change ? "We couldn’t read Calendar on this Mac, so the calendar didn’t change." :
        "RichOS reopened, but reading Calendar on this Mac failed, so nothing was connected.";
      text = "macOS gave RichOS access. " + (change ? "Try again switches to Apple Calendar with " + wanted + " once it is read. " + on : "Try again keeps your choice, Apple Calendar with " + wanted + ".");
      retry("retry");
      if (!change) other = ["Choose another calendar","connect"];
    } else if (apple && ["empty","readonly"].includes(stage)) {
      lead = stage === "empty" ? "Calendar on this Mac has no calendars, so " + (change ? same : "nothing was connected.") :
        "Rich can’t create events: Calendar has no writable default calendar.";
      text = stage === "empty" ? "Add your account in System Settings, under Internet Accounts, then check again. Or choose another calendar." :
        "Choose a default calendar you can change in Calendar settings, then check again. Or connect with Read only.";
      if (change) text += " " + on;
      retry("again","Check again");
      other = ["Choose another calendar",connected ? "change" : "connect"];
    } else if (expired && managed && !canAuthorize(activeSource())) {
      lead = "Access to " + sources[activeSource()].name + " has expired.";
      text = unavailableSource(activeSource());
      retry("connect","Choose another calendar");
    } else if (expired) {
      const address = current || recovery[0]?.account || c.account;
      const reason = {admin:"Your organization must approve RichBrief first",denied:source.who + " access was not allowed",noread:"Google didn’t allow reading your calendars",timeout:"The browser step timed out",nobrowser:"Your browser didn’t open"}[stage];
      lead = reason ? reason + ", so access for " + address + " is still expired." : "Access for " + address + " has expired.";
      text = "Rich can’t prepare your calls until you reconnect. Take Notes still works.";
      if (stage === "nobrowser") retry("again");
      else retry(managed ? "reconnect" : "workspace","Reconnect");
    } else switch (stage) {
      case "admin":
        lead = "Your organization must approve RichBrief first, so " + (change ? same : "nothing was connected.");
        text = "If you asked for approval on Microsoft’s page, Microsoft tells you when it’s decided. " + (change ? on : "Then connect again. " + off);
        break;
      case "nomailbox":
        lead = "Microsoft couldn’t open an Outlook calendar for this account, so " + (change ? same : "nothing was connected.");
        text = change ? on : "Connect the Microsoft account your calendar is on. " + off;
        break;
      case "denied": lead = source.who + " access" + account + " was not allowed" + (change ? ", so " + same : "."); break;
      case "noread": lead = "Google didn’t allow reading your calendars" + (change ? ", so " + same : ", so nothing was connected."); break;
      case "timeout": lead = "The browser step timed out" + (change ? ", so " + same : "."); break;
      case "nobrowser":
        lead = "Your browser didn’t open" + (change ? ", so " + same : ".");
        text = change ? on : "RichBrief couldn’t open your default browser, so nothing was connected.";
        retry("again");
        break;
      case "unavailable": lead = source.name + " setup isn’t available in this build."; break;
      case "failed":
        lead = change ? "We couldn’t check the calendar" + account + ", so " + same : "We couldn’t check your calendar.";
        text = change ? on : account ? source.who + " allowed access" + account + ", but reading the calendar failed. Not connected yet." : "Not connected yet.";
        retry("retry");
        break;
      case "expired":
        lead = "Access" + account + " has expired, so " + same;
        retry(access ? "access" : "change","Reconnect");
        break;
      case "wrongaccount":
        lead = source.who + " returned " + c.account + ", not " + current + ", so nothing changed.";
        text = "To use another account, choose Change calendar. " + on;
        break;
      default:
        if (connected) lead = {partial:"Google allowed reading only, so Rich can’t change events.",narrowed:"Rich no longer changes events.",widened:"Rich can change events again, each only after you approve it."}[calendarNotice] || "";
    }
    if (busy || (main?.[1] === "privacy" && privacyStep === "settings")) part(status,"span","","cc-pulse rb-cal-pulse").setAttribute("aria-hidden","true");
    if (warning) status.append($("bp-calendar-warning").content.cloneNode(true));
    if (lead) part(status,"strong",lead + " ");
    if (managed && connected && !busy && (main?.[1] === "disconnect" || other?.[1] === "disconnect" || main?.[1] === "privacy")) text = (text ? text + " " : "") + disconnectNotice;
    status.append(document.createTextNode(text));
    for (const [button,spec] of [[primary,main],[secondary,other]]) {
      button.hidden = !spec;
      button.textContent = spec?.[0] || "";
      button.dataset.action = spec?.[1] || "";
      button.disabled = recovery.some(n => n.reconnecting);
    }
    const normal = other?.[1] === "change";
    changeAccess.hidden = !normal || !managed || (!canAuthorize(activeSource()) && !granted);
    secondary.className = normal ? "rb-cal-chg" : "desk-btn";
    group.hidden = !main;
    group.classList.toggle("rb-cal-btns",!!other);
    const switching = normal && main?.[1] === "privacy";
    row.classList.toggle("is-stack",apple && ((main?.[1] === "privacy" && (!revoked || !!privacyStep || c.reopened)) ||
      (c.reopened && ["checking","failed"].includes(stage))));
    let disconnect = $("bp-calendar-disconnect");
    if (switching && !disconnect) {
      disconnect = part(group,"button","Disconnect","desk-btn");
      disconnect.id = "bp-calendar-disconnect";
      disconnect.type = "button";
      disconnect.dataset.action = "disconnect";
      disconnect.setAttribute("aria-describedby","bp-calendar-status");
    }
    if (disconnect) disconnect.hidden = !switching;
    group.append(...(switching ? [primary,changeAccess,secondary,disconnect] : normal ? [changeAccess,secondary,primary] : [primary,secondary,changeAccess]));
    if (focused) (main ? primary : row).focus({preventScroll:true});
  }

  function calendarBack() {
    const opener = calendarPick?.opener;
    calendarPick = null;
    paintPage();
    opener?.focus({preventScroll:true});
  }

  async function calendarAction(e, retryAction) {
    const opener = e.target.closest("button");
    let action = retryAction || opener?.dataset.action;
    if (!action || changingCalendar || e.detail > 1) return;
    if (action === "back") return calendarBack();
    if (action === "source" && calendarPick) {
      if (!canAuthorize(opener.dataset.src) && !savedSource(opener.dataset.src)) return;
      if (opener.dataset.src === "apple") {
        const pick = calendarPick;
        await read();
        if (pick !== calendarPick) return;
      }
      calendarPick.source = opener.dataset.src;
      paintPage();
      return;
    }
    const workspace = action === "connect" && st?.calendarOff && !st.calendarManaged && st.calendarAccounts?.length;
    if (["connect","reconnect","change","access"].includes(action) && !workspace) {
      calendarPick = {kind:action,opener};
      paintPage();
      return;
    }
    changingCalendar = true;
    const error = $("bp-calendar-error");
    error.textContent = "";
    try {
      if (action === "privacy") {
        privacyStep = "settings";
        paintPage();
        await bridge.invoke("meeting_connect_calendar",{action:"apple-privacy"});
      } else if (action === "disconnect" || workspace) {
        privacyStep = calendarNotice = calendarAttempt = calendarExpired = null;
        apply(await bridge.invoke("meeting_use_calendar",{enabled:!!workspace}));
      } else if (action === "workspace") {
        const {vendor,account} = st.calendarRecovery[0];
        apply(await bridge.invoke("meeting_reconnect_calendar",{vendor,account}));
      } else {
        if (action === "again") {
          const c = st.calendarConnect;
          action = calendarAttempt?.action || (c?.changing ? "change-" : "connect-") + (c?.manage ? "manage" : "read");
        }
        if (action === "cancel") calendarAttempt = calendarReturn = null;
        else if (action !== "retry") {
          const kind = action.split("-")[0];
          const vendor = calendarPick ? (calendarPick.source || activeSource()) : (calendarAttempt?.vendor || st.calendarConnect?.vendor || activeSource());
          if (vendor !== "apple" || applePermission === "full") privacyStep = null;
          calendarAttempt = {kind,action,vendor,edit:action.endsWith("-manage"),asked:vendor === "apple" && applePermission === "notyet"};
          if (kind === "connect" && (!st.calendarAccounts?.length || st.calendarOff)) calendarAttempt.resume = calendarReturn;
          else calendarReturn = null;
          if ((kind === "connect" || kind === "change") && (vendor !== "google" || activeSource() !== "google")) action = vendor + ":" + action;
          calendarExpired = kind === "reconnect";
          calendarNotice = "";
        }
        calendarPick = null;
        await bridge.invoke("meeting_connect_calendar",{action});
        await read();
        if (st?.calendarConnect?.stage === "idle" && !st.calendarOff && st.calendarAccounts?.length) calendarExpired = false;
      }
    } catch (err) {
      privacyStep = null;
      calendarAttempt = calendarReturn = null;
      error.textContent = String(err);
    } finally {
      changingCalendar = false;
      paintPage();
    }
  }

  function returnToCalendar() {
    if (page.hidden) window.RichNavRail.showPage("brief");
    if ($("cc-preferences").hidden) $("cc-settings").click();
    const row = $("bp-calendar-row");
    row.scrollIntoView({block:"center"});
    row.classList.add("is-back");
    row.onanimationend = e => {
      if (e.target === row) row.classList.remove("is-back");
    };
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) row.classList.remove("is-back");
    (calendarPick ? row.querySelector(".rb-cal-ask") || row : $("bp-calendar").hidden ? row : $("bp-calendar")).focus({preventScroll:true});
  }

  function paintPage() {
    if (!page) return;
    paintCalendar();
    const row = $("bp-calendar-row"), choices = $("bp-choices");
    const previous = choices.dataset.choice;
    window.RichBriefChoices(choices, st?.helpChoice, async level => {
      const result = await bridge.invoke("meeting_set_help", {level});
      apply(result);
      return result;
    }, st?.automaticPreparation);
    // A first sync can replace the example twice, once with an empty
    // calendar and again when the invitation arrives from call history.
    if (row.revealCalendar || (choices.dataset.choice !== previous &&
        (row.contains(document.activeElement) || row.classList.contains("is-back")))) {
      row.revealCalendar = false;
      requestAnimationFrame(() => {
        if (!page.hidden && !$("cc-preferences").hidden) {
          const ask = row.querySelector(".rb-cal-ask");
          (ask || row).scrollIntoView({block:ask ? "start" : "center"});
        }
      });
    }
    const recording = !!st?.recording;
    icon.hidden = !st?.available;
    // The dot also says a held call's company question is waiting (round 146).
    $("nr-brief-dot").hidden = !recording && !window.RichCallFiling?.asking?.();
    icon.setAttribute("aria-label", recording ? "RichBrief, recording a meeting" : "RichBrief");
    icon.dataset.tip = recording ? "RichBrief · recording" : "RichBrief";

    const action = $(recording ? "bp-stop" : "bp-start");
    const other = $(recording ? "bp-start" : "bp-stop");
    const movingFocus = document.activeElement === other;
    action.hidden = false;
    other.hidden = true;
    $("bp-live").hidden = !recording;
    $("bp-pause").setAttribute("aria-checked", String(!!st?.paused));
    $("bp-ready").hidden = !st?.notesReady || recording;
    for (const control of [action, $("bp-pause"), $("bp-open")]) {
      if (pending) control.setAttribute("aria-disabled", "true");
      else control.removeAttribute("aria-disabled");
    }
    if (movingFocus && !page.hidden) (recording ? action : $("bp-title")).focus({ preventScroll: true });
    pageStatus(pending || processingText() || "");
  }

  function processingText() {
    if (st?.processing === "waiting-model") return "Recording saved. Finishing setup for your notes…";
    if (st?.processing === "preparing") return "Preparing your meeting notes…";
    if (st?.processing === "transcript-failed" || st?.processing === "notes-failed") {
      return "RichBrief couldn’t prepare your meeting notes.";
    }
    return "";
  }

  function fillRetry(slot) {
    const id = slot.dataset.meetingRetry;
    const pending = retrying.has(id);
    const canRetry = (st?.retryTurns || []).includes(id);
    slot.hidden = !(canRetry || pending);
    slot.firstChild.disabled = pending;
  }

  function retrySlot(turnId) {
    if (!turnId) return null;
    const slot = document.createElement("div");
    slot.dataset.meetingRetry = turnId;
    const button = document.createElement("button");
    button.type = "button";
    button.className = "desk-btn";
    button.textContent = "Try again";
    const error = document.createElement("p");
    error.setAttribute("role", "status");
    error.hidden = true;
    button.addEventListener("click", async () => {
      if (retrying.has(turnId)) return;
      retrying.add(turnId);
      fillRetry(slot);
      error.hidden = true;
      try {
        await bridge.invoke("meeting_retry_saved", { turnId });
        if (st) st.retryTurns = (st.retryTurns || []).filter(id => id !== turnId);
      } catch (e) {
        error.textContent = String(e);
        error.hidden = false;
      } finally {
        retrying.delete(turnId);
        paint();
        fillRetry(slot);
      }
    });
    slot.append(button, error);
    fillRetry(slot);
    return slot;
  }

  const calendarSnapshots = new WeakMap();
  function paintCalendarRecovery(host, onPage = false) {
    if (!host) return;
    const notices = st?.calendarRecovery || [];
    const key = JSON.stringify([notices,applePermission,privacyStep,st?.calendarSetup,st?.calendarManaged]);
    if (calendarSnapshots.get(host) === key) return;
    calendarSnapshots.set(host, key);
    host.replaceChildren();
    host.hidden = !notices.length;
    const signingIn = notices.some(notice => notice.reconnecting);
    for (const notice of notices) {
      const name = sources[notice.vendor]?.name || "Calendar";
      const privacy = notice.vendor === "apple" && ["off","addonly"].includes(applePermission);
      const card = document.createElement("div");
      card.className = onPage ? "bp-notice" : "tl-notice";
      const text = document.createElement(onPage ? "b" : "p");
      text.className = "tl-notice-body";
      text.setAttribute("role", "status");
      text.textContent = onPage ? name + " is disconnected"
        : name + " is disconnected, so meetings on this account won’t prompt from the calendar.";
      const why = document.createElement("p");
      why.className = "tl-notice-body";
      why.textContent = onPage
        ? "Meetings on this account won’t prompt from the calendar. Calls are still detected from the microphone and Start meeting notes is right here."
        : "Calls are still detected from the microphone and Start meeting notes is in Settings.";
      const actions = document.createElement("div");
      actions.className = "desk-card-actions";
      const button = document.createElement("button");
      button.type = "button";
      button.className = onPage ? "bp-btn bp-btn-gold" : "desk-btn desk-btn--primary";
      // Its disabled label carries the current sign-in status.
      button.style.opacity = notice.reconnecting ? "1" : "";
      if (privacy) text.textContent = privacyStep === "reopen" ?
        "Quit and reopen RichOS to read Calendar again" : "Calendar access for RichOS is off in macOS";
      if (privacy) why.textContent = privacyStep === "reopen" ?
        "macOS gives RichOS calendar access only after RichOS is quit and opened again. Until then meetings won’t prompt from the calendar." :
        "Rich can’t read Calendar on this Mac, so meetings won’t prompt from the calendar.";
      const replace = st.calendarManaged && !canAuthorize(notice.vendor);
      if (replace) why.textContent = unavailableSource(notice.vendor);
      button.textContent = replace ? "Choose another calendar" : privacy ? "Open Privacy settings" : notice.reconnecting ? "Finish signing in in your browser…" : "Reconnect " + name;
      button.setAttribute("aria-label", button.textContent + " (" + notice.account + ")");
      button.disabled = signingIn;
      const waitingForOther = signingIn && !notice.reconnecting;
      button.hidden = waitingForOther;
      const error = document.createElement("p");
      error.className = "tl-notice-body";
      error.setAttribute("role", "status");
      error.hidden = !notice.failed && !notice.authorizationUrl && !waitingForOther;
      if (notice.authorizationUrl) {
        error.style.userSelect = "text";
        error.style.webkitUserSelect = "text";
        error.style.overflowWrap = "anywhere";
        error.textContent = "Couldn’t open your browser. Open this address to sign in:";
        const address = document.createElement("span");
        address.style.display = "block";
        address.style.userSelect = "all";
        address.style.webkitUserSelect = "all";
        address.textContent = notice.authorizationUrl;
        error.append(address);
      } else if (notice.failed) {
        error.textContent = "Calendar sign-in didn’t finish. Try reconnecting again.";
      } else if (waitingForOther) {
        error.textContent = "Finish signing in to the other calendar first.";
      }
      button.addEventListener("click", async () => {
        // Calls and chat must show the same notice and access choice as Settings.
        // An expired connection can still have a saved editing preference.
        if (st.calendarManaged) {
          returnToCalendar();
          const reconnect = $("bp-calendar");
          if (!calendarPick && (replace ? reconnect.dataset.action === "connect" :
              ["reconnect","privacy"].includes(reconnect.dataset.action))) reconnect.click();
          return;
        }
        button.disabled = true;
        error.hidden = true;
        try {
          apply(await bridge.invoke("meeting_reconnect_calendar", { vendor: notice.vendor, account: notice.account }));
        } catch (e) {
          error.textContent = String(e);
          error.hidden = false;
        } finally {
          if (button.isConnected) button.disabled = (st?.calendarRecovery || []).some(item => item.reconnecting);
        }
      });
      actions.append(button);
      if (notices.filter(item => item.vendor === notice.vendor).length > 1) {
        const account = document.createElement("p");
        account.className = "tl-notice-body";
        account.textContent = notice.account;
        card.append(account);
      }
      card.append(text, why, actions, error);
      host.append(card);
    }
  }

  function paint() {
    if (window.RichRedraw.defer(page, paint)) return;
    paintClock();
    paintPage();
    paintCalendarRecovery($("mn-calendar-recovery"));
    paintCalendarRecovery($("bp-cal"), true);
    for (const slot of document.querySelectorAll("[data-meeting-retry]")) fillRetry(slot);
    const chip = document.getElementById("mn-paused-chip");
    if (chip) chip.hidden = !(st && st.available && st.paused);
    // The row's time moves only while a recording runs.
    if (st && st.recording && !ticker) ticker = setInterval(paintClock, 1000);
    if (!(st && st.recording) && ticker) { clearInterval(ticker); ticker = null; }
  }

  const chip = document.getElementById("mn-paused-chip");
  if (chip) chip.addEventListener("click", async () => apply(await call("meeting_set_paused", { paused: false })));
  if (page) {
    $("cc-return").addEventListener("click", () => { calendarReturn = null; });
    window.RichNavRail.registerToolPage("brief", "RichBrief", page, {
      onShow() { read(); window.RichCallFiling?.loadHistory(); },
      onHide() { calendarReturn = null; window.RichCallFiling?.leaveHistory(); },
    });
    // Finish puts Start where Stop was. The second click of a double click (detail 2 and up) is
    // the same press repeating and starts nothing; a click of its own does (reviews
    // rv-20261214T091902Z-04c957d8-279a #2, rv-20261214T101934Z-21e9fad8-04bf #2). A repeated
    // key cannot reach Start: after Finish the focus goes to the page's title (paintPage).
    window.addEventListener("focus", async () => {
      // Only mounted Apple invitation receipts can refresh. This never
      // replays approval, opens Calendar or moves focus away from the CEO.
      for (const card of document.querySelectorAll(".rb-cal-answer")) card.checkGuests?.();
      if (!privacyStep && !calendarPick && st?.calendarConnect?.stage !== "denied" && !st?.calendarRecovery?.some(n => n.vendor === "apple")) return;
      if (privacyStep === "settings") privacyStep = "reopen";
      await read();
      if (applePermission !== "full" || changingCalendar) return;
      if (st?.calendarRecovery?.some(n => n.vendor === "apple")) {
        await call("meeting_connect_calendar",{action:"apple-resume"});
      }
      if (!privacyStep) return;
      privacyStep = null;
      if (calendarAttempt?.vendor === "apple" && st.calendarConnect?.stage === "denied" && !calendarPick) {
        await calendarAction({target:$("bp-calendar"), detail:1}, "again");
      }
    });
    $("bp-calendar-row").addEventListener("click",calendarAction);
    $("bp-calendar-row").addEventListener("keydown",e => {
      if (e.key === "Escape" && calendarPick) {
        e.stopPropagation();
        e.preventDefault();
        calendarBack();
      }
    });
    if (bridge.listen) bridge.listen("richbrief-calendar-return", returnToCalendar);
    $("cc-preferences").addEventListener("richbrief-preferences", paintPage);
    $("bp-start").addEventListener("click", e => {
      if (e.detail > 1) return;
      runPageAction("meeting_start_or_stop", { intent: "start" }, "Starting…");
    });
    $("bp-stop").addEventListener("click", () => runPageAction("meeting_start_or_stop", { intent: "finish", startedAt: st?.startedAt || null }, "Stopping…"));
    $("bp-pause").addEventListener("click", () => runPageAction("meeting_set_paused", { paused: !st?.paused }, "Saving…"));
    $("bp-open").addEventListener("click", async () => {
      if (pending || !st?.notesReady) return;
      const target = st.notesReady;
      pending = "Opening the notes…";
      paint();
      try {
        await window.RichOpenMeetingNotes(target);
      } catch (error) {
        pending = null;
        paint();
        pageStatus(String(error));
        return;
      }
      pending = null;
      paint();
    });
  }
  if (bridge.listen) bridge.listen("meeting-state", event => apply(event && event.payload !== undefined ? event.payload : event));
  read();

  if (bridge.listen) bridge.listen("meeting-capture-starting", () => window.RichOutput?.stopMeetingClip?.());

  function part(parent, tag, text, cls) {
    const child = document.createElement(tag);
    child.textContent = text;
    if (cls) child.className = cls;
    parent.appendChild(child);
    return child;
  }

  if (bridge.listen) bridge.listen("call-notes-changed", event => {
    const changed = event?.payload ?? event;
    for (const card of document.querySelectorAll(".rb-source[data-call-id]")) {
      if (card.dataset.callId === changed?.call) card.refresh?.();
    }
  });

  function sourceCard(code, source, sourceTurn) {
    const card = document.createElement("span");
    card.className = "rb-source";
    code.replaceWith(card);
    const thread = window.RichBriefThread();
    let revision = 0;
    card.refresh = async () => {
      const ticket = ++revision;
      const args = { ...source, thread, ...(sourceTurn ? {context: {sourceTurn}} : {}) };
      card.closest(".rb-dated")?.querySelector(".rb-change")?.remove();
      delete card.terms;
      delete card.dataset.recorded;
      card.classList.remove("rb-verified");
      card.textContent = source.stamp + " · Checking the source…";
      try {
        const data = await bridge.invoke("meeting_passage", { ...args, play: false });
        if (ticket !== revision || thread !== window.RichBriefThread()) return;
        card.replaceChildren();
        const status = document.createElement("span");
        status.setAttribute("role", "status");
        const recording = audioBusy(st) || data.recording;
        if (recording || !data.available) {
          part(card, "strong", source.stamp);
          status.textContent = !data.available ? "Recording unavailable." : "Playback available after recording.";
        } else {
          const play = part(card, "button", "Play from " + source.stamp, "desk-btn");
          play.type = "button";
          if (data.approximate) status.textContent = "Approximate playback. Up to 30 seconds from the transcript time.";
          play.onclick = async () => {
            play.disabled = true;
            try {
              const shown = data.companyId && data.call ? {
                company: data.companyId, call: data.call, words: data.words, speaker: data.speaker
              } : undefined;
              const file = await bridge.invoke("meeting_passage", { ...args, play: true, context: {sourceTurn, shown} });
              if (ticket !== revision || audioBusy(st) || !card.isConnected || thread !== window.RichBriefThread()) return;
              if (!window.RichOutput.openMoment(thread, { ...file, name: data.title, kind: "audio",
                points: [], meetingClip: true }, play)) status.textContent = "Reopen this conversation to play the source.";
            } catch (error) { status.textContent = String(error); }
            finally { play.disabled = false; }
          };
        }
        part(card, "strong", "  " + data.title + " · " + data.date);
        part(card, "span", data.speaker + " · “" + data.words + "”", "rb-words");
        if (data.partial) part(card, "span", "The meeting record is incomplete.", "rb-words");
        if (data.call && data.companyId && Number.isFinite(data.startsAt)) {
          const show = part(card, "button", "", "rb-open-transcript");
          const date = new Date(data.startsAt).toLocaleDateString("en-US", {month:"short",day:"numeric"});
          part(show, "b", date + " ·");
          part(show, "span", [data.title, data.speaker, source.stamp].filter(Boolean).join(" · "));
          const arrow = part(show, "span", "›");
          arrow.setAttribute("aria-hidden","true");
          show.setAttribute("aria-label", "Open transcript · " + data.date + " · " + data.title + " · " + source.stamp);
          const title = card.querySelector("strong:last-of-type");
          title?.remove();
          const words = card.querySelector(".rb-words");
          words.textContent = "“" + data.words + "”";
          card.prepend(show);
          const play = card.querySelector(".desk-btn");
          if (play) card.append(play);
          else card.querySelector("strong")?.remove();
          card.classList.add("rb-verified");
          show.type = "button";
          if (data.sourceCompany) part(show, "strong", data.sourceCompany);
          show.onclick = () => {
            if (thread !== window.RichBriefThread() || !card.isConnected || ticket !== revision) return;
            window.RichCallFiling.openSearchHit({ id:data.call, companyId:data.companyId, passage:source }, () => {
              window.RichNavRail.showPage("chats");
              if (show.isConnected && thread === window.RichBriefThread()) show.focus({preventScroll:true});
            }, window.RichBriefThreadTitle(thread));
          };
          card.dataset.recorded = String(data.startsAt);
          card.dataset.callId = data.call;
          if (!data.partial && data.action) window.RichCallActions?.promise(card, data, args,
            () => ticket === revision && thread === window.RichBriefThread());
          if (!data.partial && data.words && data.words.length <= 320) {
            card.terms = {date, words:data.words, company:data.companyId, call:data.call};
          }
        }
        card.appendChild(status);
      } catch (error) {
        if (ticket === revision) card.textContent = source.stamp + " · " + String(error);
      }
    };
    return card.refresh().then(() => card);
  }

  // Rich's prose stays in its own order. Lead with the dated records
  // from the app, independent of the order Rich quoted them in.
  async function datedPassages(body, checks) {
    const thread = window.RichBriefThread();
    const cards = await Promise.all(checks);
    if (thread !== window.RichBriefThread() || !body.isConnected ||
        cards.some(c => !body.contains(c) || !c.dataset.recorded)) return;
    const lead = body.firstElementChild;
    if (!lead?.matches(".tl-md-p") || lead.querySelector(".rb-source") ||
        new Set(cards.map(c => c.dataset.recorded)).size < 2) return;
    const records = document.createElement("section");
    records.className = "rb-dated";
    records.setAttribute("aria-label", "Meeting passages · newest first");
    const extra = document.createElement("details");
    part(extra, "summary", "More");
    cards.sort((a,b) => Number(b.dataset.recorded) - Number(a.dataset.recorded));
    // Supporting passages can accompany the two terms. Require one
    // explicit pair in chronological order, never guess from timestamps.
    const label = card => card.previousSibling?.textContent.trim().replace(/:$/, "");
    const original = cards.filter(card => label(card) === "Original terms");
    const revised = cards.filter(card => label(card) === "Revised terms");
    if (original.length === 1 && revised.length === 1) {
      const [earlier] = original, [later] = revised;
      const a = earlier.terms, b = later.terms;
      if (a && b && a.company === b.company && a.call !== b.call && a.words !== b.words &&
          Number(earlier.dataset.recorded) < Number(later.dataset.recorded)) {
        const change = part(records,"div","","rb-change");
        change.setAttribute("role","group");
        change.setAttribute("aria-label","How the terms changed");
        part(change,"span","How the terms changed","rb-change-h");
        for (const term of [a,b]) {
          if (term === b) part(change,"i","→").setAttribute("aria-hidden","true");
          const cell = part(change,"div","",term === b ? "is-now" : "");
          part(cell,"b",term.date);
          part(cell,"span",term.words);
        }
      }
    }
    for (const [index, card] of cards.entries()) {
      const parent = card.parentElement;
      const target = index < 3 ? records : extra;
      // Keep a short standalone label with the passage it introduces.
      // Leave the rest of the answer in the order Rich wrote it.
      if (parent.parentElement === body && parent.matches(".tl-md-p") &&
          parent.childElementCount === 1 && !card.nextSibling?.textContent.trim() &&
          /^[\p{L}\p{N} -]{1,40}:?$/u.test(card.previousSibling?.textContent.trim() || "")) {
        target.append(parent);
        continue;
      }
      target.append(card);
      if (parent !== body && !parent.textContent.trim() && !parent.children.length) parent.remove();
    }
    // The lead and the verified passages stay in view. Preserve the rest of
    // the original markdown in order without duplicating controls or text.
    extra.className = "rb-more";
    const prose = document.createElement("div");
    for (const node of [...body.children]) {
      if (node !== lead && node.matches(".tl-md-p,ul,ol,h1,h2,h3,h4,h5,h6,pre,blockquote,table") &&
          !node.querySelector("button,input,textarea,select,[role=alert]")) prose.append(node);
    }
    const coverage = body.querySelector(":scope > .cc-coverage");
    if (coverage) records.append(coverage);
    if (prose.childElementCount) extra.append(prose);
    if (extra.childElementCount > 1) records.append(extra);
    lead.after(records);
  }

  function button(host, label, run, primary = false) {
    const b = part(host, "button", label, "desk-btn" + (primary ? " desk-btn--confirm" : ""));
    b.type = "button";
    let status;
    b.onclick = async () => {
      if (b.disabled) return;
      b.disabled = true;
      b.setAttribute("aria-busy", "true");
      status?.remove();
      status = part(host, "span", "Working…", "rb-status");
      status.setAttribute("role", "status");
      try { await run(b); status.remove(); }
      catch (error) { status.textContent = String(error); }
      finally { b.disabled = false; b.removeAttribute("aria-busy"); }
    };
    return b;
  }

  async function check(thread, action, data = {}) {
    if (!thread || thread !== window.RichBriefThread()) throw Error("Open the original conversation first.");
    const result = await bridge.invoke("meeting_check", { thread, action, data });
    if (thread !== window.RichBriefThread()) throw Error("Return to the original conversation.");
    return result;
  }

  function proposal(code, kind, topic) {
    const thread = window.RichBriefThread();
    const card = document.createElement("span");
    card.className = "rb-card";
    code.replaceWith(card);
    function choose(label, data, receipt) {
      button(card, label, async () => {
        cancel.disabled = true;
        try {
          await check(thread, kind, data);
          card.textContent = receipt;
        } finally {
          cancel.disabled = false;
        }
      }, true);
      const cancel = button(card, "Cancel", () => {
        if (thread !== window.RichBriefThread()) throw Error("Return to the original conversation.");
        const next = proposal(card, kind, topic);
        part(next, "span", "No new check selected.", "rb-status").setAttribute("role","status");
        next.querySelector("button").focus();
      });
    }
    if (kind === "draft") {
      button(card, "Choose the draft to check", async () => {
        const picked = await bridge.invoke("meeting_pick_draft", {thread});
        if (!picked || thread !== window.RichBriefThread()) return;
        if (!picked.startedAt) throw Error("Start recording in this conversation first.");
        card.replaceChildren();
        part(card, "strong", topic + " · " + window.RichBriefCompany(thread));
        part(card, "span", picked.path + " · revision " + picked.revision.slice(0, 12), "rb-words");
        part(card, "span", picked.preview, "rb-preview");
        part(card, "span", "Check this copy during this recording. Nothing will be changed or sent.", "rb-words");
        choose("Check this draft", {topic, token:picked.token, startedAt:picked.startedAt},
          "Selected for this recording. You can cancel below.");
      });
    } else {
      button(card, "Choose the calendar occurrence", async () => {
        const events = await check(thread, "events");
        if (!events.length) throw Error("No verified upcoming invitations. Ask Rich to check the meeting record directly.");
        card.replaceChildren();
        part(card, "strong", "Which event should I check for this company?");
        for (const invite of events) {
          const label = invite.title + " · " + new Date(invite.start).toLocaleString();
          const copies = events.filter(other => other.start === invite.start && other.title === invite.title);
          const calendar = invite.vendor + (copies.length > 1 ? " · calendar ending " + invite.account.slice(-6) : "");
          button(card, label + " · " + invite.organizer + (copies.length > 1 ? " · " + calendar : ""), () => {
            card.replaceChildren();
            part(card, "strong", label);
            part(card, "span", "For " + window.RichBriefCompany(thread) + " · " + calendar, "rb-words");
            part(card, "span", "Organizer · " + invite.organizer, "rb-words");
            part(card, "span", "Participants · " + invite.people.join(", "), "rb-words");
            part(card, "span", "Check once about ten minutes before this occurrence. Pausing meeting prompts silences the check.", "rb-words");
            choose("Check before this event", {invite}, "Selected. You can cancel below.");
          });
        }
      });
    }
    return card;
  }

  async function preview(thread, id, from) {
    const data = await check(thread, "preview", {id});
    const view = document.createElement("div");
    view.className = "rb-review";
    view.dataset.title = data.path.split("/").pop();
    view.dataset.subtitle = "Review changes";
    const actions = part(view,"div","","rb-actions");
    part(view, "strong", data.changed ? "The draft changed. Review this version." : "Review the corrected copy");
    const location = part(view, "details", "");
    part(location,"summary",view.dataset.title + " · revision " + data.revision.slice(0,12));
    part(location,"span",data.path);
    part(view, "p", "Choose which dates to change. The original, its recipients and its schedule stay under your control.");
    const body = part(view, "div", "", "rb-document");
    const picks = [];
    data.parts.forEach((text, i) => {
      body.appendChild(document.createTextNode(text));
      if (i === data.parts.length - 1) return;
      const change = part(body, "label", "", "rb-change");
      const pick = part(change, "input", "");
      pick.type = "checkbox";
      pick.checked = !data.manual;
      pick.setAttribute("aria-label", "Change occurrence " + (i + 1) + " from " + data.old + " to " + data.new);
      picks.push(pick);
      part(part(change, "span", "Original "), "del", data.old);
      part(part(change, "span", data.manual ? "If selected " : "Proposed "), "ins", data.new);
    });
    const line = part(view, "p", data.manual ? "0 of " + picks.length + " changes selected." : picks.length + " proposed. No copy saved here yet.", "rb-state");
    actions.after(line);
    line.setAttribute("role", "status");
    let savedText;
    const save = button(actions, "Save corrected copy", async () => {
      const selected = picks.map(p => p.checked);
      picks.forEach(p => { p.disabled = true; });
      copy.disabled = reload.disabled = true;
      let answer;
      try {
        answer = await check(thread, "save", {id, revision:data.revision, picks:selected});
      } catch (error) {
        picks.forEach(p => { p.disabled = false; });
        line.textContent = String(error);
        return;
      } finally {
        copy.disabled = reload.disabled = false;
      }
      line.textContent = "Saved separately at " + answer.saved + ". Update the original in your mail app.";
      if (answer.outputUnavailable) line.textContent += " I couldn’t add the file to the conversation.";
      save.remove();
      reload.remove();
      openSaved(actions,answer.saved);
      savedText = answer.copy;
      copy.focus();
    }, true);
    const copy = button(actions, "Copy corrected text", async () => {
      const selected = picks.map(p => p.checked);
      line.textContent = "";
      if (thread !== window.RichBriefThread()) throw Error("Return to the original conversation.");
      if (savedText != null) {
        await navigator.clipboard.writeText(savedText);
      } else {
        save.disabled = reload.disabled = true;
        picks.forEach(p => { p.disabled = true; });
        try {
          await check(thread,"copy",{id,revision:data.revision,picks:selected});
        } catch (error) {
          line.textContent = String(error);
          return;
        } finally {
          save.disabled = reload.disabled = false;
          picks.forEach(p => { p.disabled = false; });
        }
      }
      line.textContent = "Copied. Paste into the original and check the schedule and recipients.";
    });
    const reload = button(actions, "Review latest version", () => preview(thread,id,from));
    copy.disabled = save.disabled = !picks.some(p => p.checked);
    body.onchange = () => {
      copy.disabled = save.disabled = !picks.some(p => p.checked);
      line.textContent = picks.filter(p => p.checked).length + " of " + picks.length + " changes selected.";
    };
    window.RichOutput.reviewMeeting(thread, view, from);
  }

  function openSaved(host, path) {
    button(host, "Open saved copy", from => window.RichOutput.openSavedMeeting(path,from));
  }

  function quote(code, text) {
    const card = document.createElement("span");
    card.className = "rb-card rb-quote";
    code.replaceWith(card);
    const thread = window.RichBriefThread();
    const filled = v => typeof v === "string" && v.trim().length > 0 && v.length <= 2000;
    // Earlier answers can store the three parts of a citation separately.
    // Never silently discard qualifiers or stringify an incomplete object.
    function citation(value, fields) {
      if (filled(value)) return value;
      if (!value || Object.keys(value).length !== fields.length ||
          !fields.every(key => filled(value[key]))) throw Error();
      return fields.map(key => value[key]).join(" · ");
    }
    const taxLabels = new Map([["none","No tax applies."],["included","Tax included."],["itemized","Tax shown as a line item."]]);
    let q, money;
    try {
      q = JSON.parse(text);
      q.agreement = citation(q.agreement, ["meeting", "date", "timestamp"]);
      q.prices = citation(q.prices, ["file", "revision", "rows"]);
      if (!taxLabels.has(q.tax) || ![q.recipient,q.email,q.subject,q.terms,q.currency].every(filled)
          || !/^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$/.test(q.email)
          || /[\r\n]/.test(q.recipient + q.subject) || !/^[A-Z]{3}$/.test(q.currency)
          || !Array.isArray(q.items) || !q.items.length || q.items.length > 100) throw Error();
      const fmt = new Intl.NumberFormat(undefined,{style:"currency",currency:q.currency,currencyDisplay:"code"});
      if (fmt.resolvedOptions().maximumFractionDigits !== 2) throw Error();
      money = cents => fmt.format(cents / 100);
      let total = 0;
      for (const row of q.items) {
        if (!filled(row.name) || ![row.quantity,row.unitCents].every(n => Number.isSafeInteger(n) && n > 0)) throw Error();
        total += row.quantity * row.unitCents;
      }
      if (q.tax === "itemized" && q.items.length < 2) throw Error();
      if (!Number.isSafeInteger(total) || total > 1e14 || total !== q.totalCents) throw Error();
    } catch (_) {
      card.textContent = "Quote incomplete. Ask Rich to verify the recipient, prices, tax and total before sharing.";
      return;
    }
    part(card,"strong",q.recipient + " · " + money(q.totalCents));
    button(card,"Review quote", from => {
      if (thread !== window.RichBriefThread()) throw Error("Return to the original conversation.");
      const view = document.createElement("div");
      view.className = "rb-review";
      view.dataset.title = "Quote for " + q.recipient;
      view.dataset.subtitle = "Draft for your review";
      const actions = part(view,"div","","rb-actions");
      const lines = q.items.map(r => r.name + " · " + r.quantity + " × " + money(r.unitCents) + " = " + money(r.quantity * r.unitCents));
      const mail = ["To: " + q.recipient + " <" + q.email + ">", "Subject: " + q.subject, "", ...lines,
        "Total: " + money(q.totalCents), taxLabels.get(q.tax), "", q.terms].join("\n");
      const doc = part(view,"div","","rb-paper");
      part(doc,"strong","To");
      part(doc,"span","  " + q.recipient + " <" + q.email + ">");
      const subject = part(doc,"p","");
      part(subject,"strong","Subject");
      part(subject,"span","  " + q.subject);
      const items = part(doc,"ul","","rb-items");
      for (const item of q.items) {
        const row = part(items,"li","");
        part(row,"strong",item.name);
        const math = part(row,"div","");
        part(math,"span",String(item.quantity));
        math.append(" × ");
        part(math,"span",money(item.unitCents));
        math.append(" = ");
        part(math,"span",money(item.quantity * item.unitCents));
      }
      part(doc,"strong","Total · " + money(q.totalCents),"rb-total");
      part(doc,"p",taxLabels.get(q.tax));
      part(doc,"p",q.terms);
      part(view,"strong","Sources for your review");
      part(view,"p",q.agreement);
      part(view,"p",q.prices);
      const status = part(view,"p","The line items add up. Check the sources and recipient before copying. Nothing has been sent.");
      status.className = "rb-state";
      status.setAttribute("role","status");
      actions.after(status);
      const label = part(view,"label","");
      const tick = part(label,"input","");
      tick.type = "checkbox";
      label.appendChild(document.createTextNode(" I checked the recipient, prices, tax and terms against these sources."));
      const copy = button(actions,"Copy quote",async () => {
        if (!tick.checked || thread !== window.RichBriefThread()) return;
        await navigator.clipboard.writeText(mail);
        status.textContent = "Copied without the source notes. Review and send in your mail app.";
      },true);
      const save = button(actions,"Save a copy",async () => {
        if (!tick.checked) return;
        const answer = await check(thread,"saveQuote",{mail,sources:[q.agreement,q.prices]});
        status.textContent = "Saved a separate draft at " + answer.saved + ". Nothing has been sent.";
        if (answer.outputUnavailable) status.textContent += " I couldn’t add it to Output.";
        save.remove();
        openSaved(actions,answer.saved);
      });
      copy.disabled = save.disabled = true;
      tick.onchange = () => { copy.disabled = save.disabled = !tick.checked; };
      window.RichOutput.reviewMeeting(thread,view,from);
    },true);
  }

  function liveSource(code, text) {
    const match = /^(\S+)\s+((?:\d+:)?\d{1,2}:\d\d)\s+(.+)$/s.exec(text);
    code.className = "rb-source";
    if (!match) {
      code.textContent = text + " · Live text can still change.";
      return null;
    }
    const [,session,stamp,raw] = match;
    const words = raw.trim().replace(/^["“](.*)["”]$/s,"$1");
    const card = document.createElement("span");
    card.className = "rb-source rb-live";
    code.replaceWith(card);
    const toggle = part(card,"button",stamp,"desk-btn");
    toggle.type = "button";
    const label = part(card,"span","Live excerpt · Source unverified");
    const detail = part(card,"span","", "rb-words");
    part(detail,"strong","Speaker not identified");
    part(detail,"span","“" + words + "”","rb-words");
    const origin = part(detail,"span",session,"rb-words");
    part(detail,"span","Live text can still change.","rb-words");
    detail.hidden = true;
    toggle.setAttribute("aria-expanded","false");
    toggle.setAttribute("aria-label","Show or hide the words at " + stamp);
    toggle.onclick = () => {
      detail.hidden = !detail.hidden;
      toggle.setAttribute("aria-expanded",String(!detail.hidden));
    };
    return {session,stamp,words,markVerified(meeting) {
      label.textContent = meeting + " · Provisional";
      origin.textContent = "Matched the saved excerpt at " + stamp + ".";
    }};
  }

  async function coverage(code, text, sources) {
    const thread = window.RichBriefThread();
    code.className = "rb-coverage";
    const [session,id] = text.split(" ");
    code.textContent = "Checking the recorded interval…";
    try {
      const quotes = sources.map(s => [s.stamp,s.words,s.session]);
      const d = await bridge.invoke("meeting_coverage",{thread,session,id,quotes});
      if (thread !== window.RichBriefThread()) return;
      sources.forEach((s,i) => { if (d.matched?.[i]) s.markVerified(d.meeting); });
      const start = d.fromMs, end = d.throughMs;
      if (!(end > start)) throw Error();
      const firstSecond = ms => Math.floor(ms / 1000);
      const lastSecond = ms => Math.ceil(ms / 1000);
      code.replaceChildren();
      part(code,"strong",d.meeting + (d.segments ? " · Elapsed across recordings · " : " · ") + clock(firstSecond(start)) + " to " + clock(lastSecond(end)));
      const bar = part(code,"span","","rb-bar");
      bar.setAttribute("aria-hidden","true");
      // Keep the measured bar exact. In the whole-second label, a missing
      // tail and the break immediately after it can round into the same second.
      const missing = [];
      for (const [a,b] of d.gaps) {
        const from = firstSecond(a), to = lastSecond(b), previous = missing.at(-1);
        if (previous && from <= previous.to) previous.to = Math.max(previous.to,to);
        else missing.push({from,to});
        const gap = part(bar,"span","");
        gap.style.left = (100 * (a - start) / (end - start)) + "%";
        gap.style.width = (100 * (b - a) / (end - start)) + "%";
      }
      const scope = d.limited ? "Limited to the last 15 minutes. " :
        d.requestedSeconds === 60 ? "Last minute. " : "";
      const gaps = missing.length ? "Missing " + missing.map(({from,to}) => clock(from) + " to " + clock(to)).join(", ") + "." :
        "I read this whole interval.";
      part(code,"span",scope + (d.beforeRecording ? "The request starts before this recording. " : "") +
        (d.rejoined && !d.segments ? "This covers only the rejoined segment. " : "") + gaps + " Live text can still change.");
    } catch (_) { code.textContent = "I couldn’t verify coverage. Parts of the discussion may be missing."; }
  }

  // Each card is a projection of the ordinary assignment register. Never start
  // work from a rendered message or invent a running state while awaiting it.
  function jobs(root, thread, assignments, stop) {
    const grouped = new Map();
    const prefix = "ledger:" + thread + ":";
    for (const row of assignments.rows) {
      if (!row.turnRef?.startsWith(prefix) || ["check","investigate"].includes(row.kind)) continue;
      const id = row.turnRef.slice(prefix.length);
      if (!grouped.has(id)) grouped.set(id,[]);
      grouped.get(id).push(row);
    }
    for (const section of root.querySelectorAll(".tl-turn[data-turn-id]")) {
      const rows = grouped.get(section.dataset.turnId);
      const marker = section.querySelector(".rb-job");
      let card = section.querySelector(".rb-assignment");
      if (!marker && !card && !(rows && st?.conversation?.thread === thread)) continue;
      if (!card) card = part(section,"div","","rb-assignment rb-card");
      const key = JSON.stringify([rows,!!assignments.error]);
      if (card.dataset.key === key) continue;
      card.dataset.key = key;
      card.replaceChildren();
      if (!rows) {
        card.textContent = "I can’t confirm a job for this request yet. Check its status before asking again.";
        continue;
      }
      window.RichWorkSummary.renderAssignments({rows},card,stop);
    }
  }
  async function reveal(thread, id, host) {
    const data = await check(thread, "review", {id});
    if (!host.isConnected) host = $("meeting-checks");
    ++checkRead;
    revealedThread = thread;
    host.replaceChildren();
    part(host, "strong", data.summary);
    const proof = part(host, "code", data.evidence.source + " · “" + data.evidence.words + "”", "rb-source");
    const source = window.RichTimeline.meetingSource(data.evidence.source.replace("brief-source ", "meeting-source "));
    if (data.evidence.call && data.evidence.companyId) {
      proof.textContent = "“" + data.evidence.words + "”";
      const date = new Date(data.evidence.at).toLocaleDateString(undefined,{month:"short", day:"numeric", year:"numeric"});
      button(host, date + " · " + data.evidence.meeting, async () => {
        const current = await check(thread, "review", {id});
        if (!host.isConnected || revealedThread !== thread || current.version !== data.version) return;
        window.RichCallFiling.openSearchHit({id:current.evidence.call,companyId:current.evidence.companyId},
          () => window.RichNavRail.showPage("chats"), window.RichBriefThreadTitle(thread));
      });
    } else if (source) sourceCard(proof, source);
    else proof.textContent = data.evidence.source.replace(/^brief-live /, "") + " · “" + data.evidence.words + "” · Live text can still change.";
    if (data.old) {
      const dates = part(host,"p","","rb-dates");
      part(dates,"span","Was ");
      part(dates,"del",data.old);
      part(dates,"span","Now ");
      part(dates,"ins",data.new);
      part(host, "p", data.path + " · revision " + data.revision.slice(0,12));
      if (data.saved) {
        part(host,"p","Separate copy saved at " + data.saved + ". Check the original schedule and recipients yourself.");
        openSaved(host,data.saved);
      }
      else button(host, "Review " + data.count + (data.count === 1 ? " change" : " changes"), b => preview(thread,id,b), true);
    } else {
      part(host, "p", data.invite.title + " · " + new Date(data.invite.start).toLocaleString());
      part(host, "p", data.coverage);
      button(host, "Draft quote", async action => {
        // A calendar refresh can change the audience while the finding stays open.
        const current = await check(thread, "review", {id});
        if (!action.isConnected || revealedThread !== thread) return;
        window.RichBriefPrepare(thread,
          "Draft a quote for my review before “" + current.invite.title + "”. Check the recipient, terms, approved prices, tax and arithmetic. Ask about any missing details before preparing a draft. When verified, show the RichBrief quote review control here with the sources. Leave sending to me.\n\n" +
          "The invitation lists " + current.invite.people.join(", ") + ". The meeting record says “" + current.evidence.words +
          "” (" + current.evidence.meeting + ", " + (current.evidence.call ? new Date(current.evidence.at).toLocaleDateString() : current.evidence.source.split(" ").pop()) + ").");
      }, true);
    }
    button(host, "Close finding", () => { revealedThread = null; return refreshChecks(true); });
    host.hidden = false;
    host.tabIndex = -1;
    host.focus();
  }

  let checkThread, revealedThread, checkRead = 0, openingFinding = null, lastRequest;
  async function refreshChecks(force = false) {
    const host = $("meeting-checks");
    if (!host) return;
    const thread = window.RichBriefThread?.();
    if (thread && thread === revealedThread) return;
    revealedThread = null;
    if (!force && thread === checkThread) return;
    const ticket = ++checkRead;
    // The new chat can be visible before the bridge accepts its first
    // read. Only keep cards across a refresh of the same chat.
    if (thread !== checkThread || !thread || !st?.available) {
      host.hidden = true;
      host.replaceChildren();
    }
    checkThread = thread;
    if (!thread || !st?.available) return;
    if (window.RichRedraw.defer(host, () => refreshChecks(true))) return;
    try {
      const rows = await check(thread, "list");
      if (ticket !== checkRead) return;
      if (window.RichRedraw.defer(host, () => refreshChecks(true))) return;
      const expanded = host.querySelector("details")?.open;
      const focused = host.contains(document.activeElement) && document.activeElement;
      const id = focused && focused.closest(".rb-selection")?.dataset.check;
      host.replaceChildren();
      const earlier = document.createElement("details");
      part(earlier, "summary", "Earlier meeting checks");
      earlier.open = !!expanded;
      for (const row of rows) {
        if (!row.armed && !row.found && row.status === "Canceled.") continue;
        const past = !row.armed && (!row.found || row.revealed);
        const card = part(past ? earlier : host, "div", "", "rb-selection");
        card.dataset.check = row.id;
        if (row.found) {
          part(card, "span", row.revealed ? row.label + " " : "RichBrief has a finding. ");
          button(card, row.saved ? "Show saved copy" : "Review finding", () => reveal(thread,row.id,host), true);
          if (!row.revealed) button(card,"Dismiss",() => check(thread,"dismiss",{id:row.id}));
        } else {
          const detail = row.start ? " · " + new Date(row.start).toLocaleString() :
            row.revision ? " · revision " + row.revision.slice(0,12) : "";
          part(card, "span", row.label + detail + " · " + row.status + " ");
        }
        if (row.armed) button(card, "Cancel check", () => check(thread,"cancel",{id:row.id}));
      }
      if (earlier.childElementCount > 1) host.appendChild(earlier);
      host.hidden = !host.childElementCount;
      if (id) {
        const row = host.querySelector(`[data-check="${CSS.escape(id)}"]`);
        [...(row?.querySelectorAll("button") || [])].find(b => b.textContent === focused.textContent)?.focus({preventScroll:true});
      } else if (focused && focused.matches("summary")) earlier.querySelector("summary").focus({preventScroll:true});
    } catch (_) { if (ticket === checkRead) checkThread = null; }
  }

  async function openFinding(request) {
    if (!request || openingFinding === request.id || lastRequest === request.request) return;
    lastRequest = request.request;
    openingFinding = request.id;
    try {
      await window.RichBriefOpenThread(request.thread);
      revealedThread = null;
      await refreshChecks(true);
      await reveal(request.thread,request.id,$("meeting-checks"));
    } catch (error) {
      const host = $("meeting-checks");
      if (host) { host.hidden = false; part(host,"p",String(error),"rb-status"); }
    } finally { openingFinding = null; }
  }
  if (bridge.listen) bridge.listen("meeting-check-changed", () => {
    if (!openingFinding) refreshChecks(true);
  });

  function calendarWhen(event) {
    const day = {weekday:"long",month:"long",day:"numeric"};
    const allDay = /^\d{4}-\d\d-\d\d$/.test(event.start);
    const start = new Date(event.start), end = new Date(event.end);
    if (allDay) {
      day.timeZone = "UTC";
      end.setUTCDate(end.getUTCDate() - 1);
    }
    if (start.getFullYear() !== new Date().getFullYear() || start.getFullYear() !== end.getFullYear()) day.year = "numeric";
    const date = value => value.toLocaleDateString("en-US",day);
    const same = date(start) === date(end);
    if (allDay) return [date(start) + (same ? "" : " to " + date(end)), "All day"];
    const time = value => value.toLocaleTimeString("en-US",{hour:"numeric",minute:"2-digit",timeZoneName:"short"});
    if (!same) return [date(start) + ", " + time(start),date(end) + ", " + time(end)];
    const first = time(start).split(" "), last = time(end).split(" ");
    while (first.length > 1 && first.at(-1) === last[first.length-1]) first.pop();
    return [date(start),first.join(" ") + " to " + time(end)];
  }

  function calendarCard(code, id) {
    const thread = window.RichBriefThread(), host = document.createElement("div");
    host.className = "rb-cal-answer";
    const parent = code.parentElement;
    (parent?.tagName === "P" && parent.textContent.trim() === code.textContent ? parent : code).replaceWith(host);
    const lead = text => part(host,"p",text,"rb-l1");
    function button(parent,text,run,primary) {
      const b = part(parent,"button",text,primary ? "desk-btn desk-btn--primary" : "desk-btn");
      b.type = "button";
      b.onclick = run;
    }
    function settings() {
      button(part(host,"p","","rb-acts"),"Open RichBrief settings",() => {
        if (!thread || thread !== window.RichBriefThread()) return;
        const request = host.closest(".tl-turn")?.dataset.turnId;
        returnToCalendar();
        calendarReturn = window.RichBriefCalendarReturn(thread, request);
      });
    }
    if (id === "settings") {
      settings();
      return;
    }
    if (id === "read-only" || id === "disconnected") {
      const account = st?.calendarAccounts?.[0];
      if (id === "disconnected" || !account || st?.calendarOff) {
        lead("I can’t do that: no calendar is connected.");
        part(host,"p","I read and change your calendar only through RichBrief’s Calendar connection.");
      } else {
        lead("I can’t do that: I can only read " + account + ".");
        const help = part(host,"p","To let me change events, choose ");
        part(help,"b","Read and manage events");
        help.append(" under Change access in RichBrief’s settings. I would still ask you before each change.");
      }
      settings();
      return;
    }
    let pending, receipt, reviewSource = activeSource();
    async function review(action, revision) {
      // A first click from Calendar can focus this window and start a read
      // before the click arrives. The explicit open supersedes that read.
      if (thread !== window.RichBriefThread()) return;
      if (pending && !(pending.refresh && action === "calendar")) return;
      const refresh = !!receipt && action === "show";
      const request = {refresh};
      pending = request;
      if (!refresh) for (const b of host.querySelectorAll("button")) b.disabled = true;
      try {
        const answer = await bridge.invoke("meeting_calendar_review",{thread,id,action,revision});
        if (pending !== request || thread !== window.RichBriefThread()) return;
        if (receipt && answer.stage !== "ready") throw new Error();
        if (refresh && JSON.stringify(answer.guestStatus) === JSON.stringify(receipt.guestStatus)) return;
        host.replaceChildren();
        paint(answer);
      } catch {
        if (pending !== request || thread !== window.RichBriefThread()) return;
        if (receipt) {
          host.replaceChildren();
          paint({...receipt,guestStatus:null});
          return;
        }
        host.replaceChildren();
        lead(action === "approve" ? "I can’t confirm this change. Check " + sources[reviewSource].name + " before you ask me again."
          : "Ask Rich to check the calendar again.");
      } finally {
        if (pending === request) pending = null;
      }
      if (action !== "show") {
        host.firstChild.tabIndex = -1;
        host.firstChild.focus();
      }
    }

    function paint({proposal,revision,stage,account:other,guestStatus}) {
      const {before,event,account,action,guests} = proposal;
      reviewSource = proposal.vendor || "google";
      const apple = reviewSource === "apple", outlook = reviewSource === "microsoft";
      const who = apple ? "Calendar" : sources[reviewSource].who;
      const invite = apple && action === "create" && proposal.inviteInCalendar?.join(", ");
      const listed = guestStatus?.listed;
      const missing = invite && listed ? proposal.inviteInCalendar.filter(g => !listed.includes(g)) : [];
      const pendingGuests = missing.join(", ");
      // Losing permission is no evidence that the missing guests were added.
      const lastPending = listed ? pendingGuests : receipt?.lastPending ?? invite;
      const app = apple ? "Calendar" : outlook ? "Outlook" : "Google Calendar";
      const [service,...names] = apple ? account.split(" · ") : [];
      const target = names.length ? names.join(" · ") + " (" + service + ")" : account;
      const create = action === "create", cancel = action === "cancel";
      const linked = !!proposal.richmeet;
      const rename = before && before.title !== event.title, relocate = before && before.location !== event.location;
      const moving = before && (before.start !== event.start || before.end !== event.end);
      const move = moving && !rename && !relocate;
      const title = (before || event).title || "Untitled event";
      const [verb,yes,no,what] = create ? ["Create","Create event","Don’t create","created"] :
        cancel ? ["Cancel","Cancel event","Keep event","canceled"] :
        move ? ["Move","Move event","Don’t move","moved"] : ["Change","Save changes","Don’t change","saved"];
      const question = rename && !moving ? "Rename " + title + (relocate ? " and change where it is" : "") : verb + " " + title;
      const when = calendarWhen(event).join(", ");
      const location = (event.location || "").trim();
      const where = location && !/^(?:https:\/\/)?meet\.richos\.ceo\/\S+$/i.test(location) ? ", in " + location : "";
      const notify = guests.join(", "), nobody = who + " wasn’t asked to notify anyone.";
      const done = create ? "Created. " + title + " is on " + when + "." :
        cancel ? "Canceled. " + title + " is off your calendar." :
        move ? "Moved. " + title + " is now " + when + "." :
        moving ? "Saved. " + (event.title || title) + " is now " + when + where + "." :
        "Saved. The event is now " + (event.title || title) + where + ".";
      const ask = stage === "review" || stage === "stale";
      let state, recover = false;
      if (stage === "review") {
        lead(question + "? Nothing changes until you approve.");
        if (linked) part(host,"p",cancel ? "This cancels the RichMeet call and the calendar event. The guest link will stop working." :
          "This changes both the RichMeet call and the calendar event. The guest link stays the same.");
      } else if (linked && stage === "call-conflict") {
        lead("Your RichMeet opening has unsaved changes.");
        state = "The call and calendar event are unchanged. Review the opening first.";
      } else if (linked && stage === "call-running") {
        lead("The RichMeet call is still in progress.");
        state = "I left the calendar event alone. You can end the call on the host page.";
      } else if (linked && stage === "call-unconfirmed") {
        lead("RichMeet didn’t confirm the change.");
        state = "I left the calendar event alone. Check the call before trying again.";
      } else if (linked && stage === "rename-only") {
        lead("Renamed the RichMeet call to " + event.title + ". I couldn’t confirm the new time.");
        state = "I left the calendar event alone. Check the call time before updating the calendar.";
      } else if (linked && (stage === "calendar-failed" || stage === "calendar-unconfirmed")) {
        lead(cancel ? "The RichMeet call is canceled. Its guest link no longer works." :
          "The RichMeet call is updated.");
        state = stage === "calendar-failed" ? "The calendar change failed. Ask me to update just the calendar event." :
          "I couldn’t confirm the calendar change. Check " + app + " before trying again.";
      } else if (linked && stage === "uncertain") {
        lead("I couldn’t confirm what changed.");
        state = "Check the RichMeet call and " + app + " before trying again.";
      } else if (stage === "stale") {
        lead("Not " + what + ": " + title + " was edited in " + app + " after you approved.");
        part(host,"p","Nothing was changed. " + nobody + " This is the event now. Nothing changes until you approve again.");
      } else if (stage === "ready") {
        lead(apple ? "Saved on this Mac" + (pendingGuests ? ", without " + pendingGuests : "") + ". " + done.slice(done.indexOf(". ") + 2) : done);
        if (invite) {
          receipt = {proposal,revision,stage,guestStatus,lastPending};
          host.checkGuests = () => review("show",null);
          const cloud = service === "iCloud";
          state = "Saved on this Mac.";
          if (!listed) state += " I can’t check the guest list in Calendar.";
          else {
            if (listed.length) {
              state += " Calendar shows " + listed.join(", ") + (listed.length === 1 ? " as a guest" : " as guests");
              if (cloud && !missing.length) state += listed.length === 1 ?
                " and sends the invitation when it syncs to iCloud" : " and sends the invitations when it syncs to iCloud";
              state += ".";
            } else if (!guestStatus.hasGuests) state = "Saved on this Mac, without guests.";
            if (pendingGuests) {
              state += " " + pendingGuests + (missing.length === 1 ? " isn’t" : " aren’t") + " invited yet.";
              if (cloud) state += " Calendar syncs the event to iCloud.";
            }
          }
        } else state = apple ? "Saved on this Mac. Calendar syncs the change to " + service + "." :
          (outlook ? "Done in Outlook." : "Done on Google Calendar.") + (notify ? " " + who + " was asked to notify " + notify + "." : "");
      } else if (stage === "declined") {
        lead(linked && cancel ? "You kept the event. No need to send a cancellation." : "Nothing changed.");
        state = linked ? "The RichMeet call and calendar event are unchanged." : "Not " + what + ". " + nobody;
      } else if (stage === "otheracct") {
        lead("Not " + what + ": RichBrief now uses " + other + " and this was for " + account + ".");
        state = "Nothing changed. " + nobody + " Ask me again to change " + other + "’s calendar.";
      } else if (["inactive","read-only","denied","refused"].includes(stage)) {
        lead("Not " + what + ": I can no longer change events on " + account + ".");
        state = "Nothing changed. " + nobody;
        recover = true;
      } else if (["changed","unsupported","unavailable"].includes(stage)) {
        lead("Not " + what + ". Ask me to check the event again.");
        state = "Nothing changed. " + nobody;
      } else {
        lead("I can’t tell whether " + title + " was " + what + ".");
        part(host,"p",who + " didn’t confirm the change in time. Check " + app + " before you ask me again" +
          (create ? ", so it isn’t created twice." : "."));
        state = "Not confirmed." + (notify ? " If the change went through, " + who + " was asked to notify " + notify + "." : "");
      }
      if (linked && stage === "ready") state = (cancel ? "The RichMeet call is canceled. " : "The RichMeet call is updated. ") + state;
      const card = part(host,"div","","rb-change rb-calx");
      card.setAttribute("role","group");
      card.setAttribute("aria-label","Calendar change");
      const destination = apple ? target + (create ? ", your default calendar" : "") + ", in Calendar on this Mac" :
        (outlook ? "main Outlook calendar of " : "primary calendar of ") + account;
      part(card,"span",title + " · " + destination,"rb-change-h");
      function column(label,lines) {
        const box = part(card,"div","",label === "After" ? "is-now" : "");
        part(box,"b",label);
        const content = part(box,"span","");
        lines.forEach((line,i) => {
          if (i) content.append(document.createElement("br"));
          // Keep the address copyable, with natural breaks between its parts.
          const address = /^(https:\/\/meet\.richos\.ceo\/)([^/\s]+\/)([^/\s]+)$/.exec(line);
          if (!address) content.append(line);
          else address.slice(1).forEach((segment,index) => {
            if (index) content.append(document.createElement("wbr"));
            part(content,"span",segment,"rb-address-part");
          });
        });
      }
      function lines(e) {
        const list = [];
        if (rename || relocate || (create && proposal.joining)) list.push(e.title || "Untitled event");
        if (relocate || e.location) list.push(e.location || "No location");
        if (create && proposal.joining) list.push(proposal.joining);
        if (create || cancel || moving) list.push(...calendarWhen(e));
        return list.length ? list : [e.title || title];
      }
      if (!linked || ask || stage === "ready") {
        column("Before",create ? ["Not on your calendar"] : lines(before));
        part(card,"i","→").setAttribute("aria-hidden","true");
        column("After",cancel ? ["Canceled","Off your calendar"] : lines(event));
        if (!create && !cancel && !moving) part(card,"p",when + ", unchanged.");
      }
      if (ask) {
        if (invite) {
          const note = part(card,"p","","rb-calx-note");
          part(note,"strong",invite + " can’t be invited from RichOS.");
          note.append(" Calendar on this Mac doesn’t let apps add guests. I create the event without guests and open it in Calendar, where you add " + invite + " and send the invitation. To have me send invitations, connect Google or Microsoft directly.");
        } else part(card,"p",notify ? who + " will be asked to notify " + notify + "." :
          linked ? "There are no guests on this calendar event." : "There are no guests to notify.");
        const actions = part(card,"p","","rb-acts");
        const choose = action => e => {
          if (e.isTrusted && host.isConnected) review(action,revision);
        };
        button(actions,invite ? "Create, then open in Calendar" : yes,choose("approve"),true);
        button(actions,no,choose("decline"),false);
      } else {
        const complete = stage === "ready" && (!invite || (listed && !missing.length));
        const line = part(card,"p","",complete ? "rb-state is-closed" : "rb-state");
        if (complete) calendarIcon(line,"check");
        if (stage === "uncertain") line.append($("bp-calendar-warning").content.cloneNode(true));
        part(line,"span",state);
        if (invite && !complete && stage === "ready") {
          const label = pendingGuests ? "Open in Calendar to invite " + pendingGuests :
            "Open in Calendar to check " + (lastPending || invite);
          button(part(card,"p","","rb-acts"),label, e => {
            if (e.isTrusted && host.isConnected) review("calendar",revision);
          },true);
        }
        if (recover) settings();
      }
    }
    review("show",null);
  }

  function copyText(text) {
    if (!text.includes("`brief-")) return text;
    return text.replace(/`brief-(?:quote|watch|event|job|calendar|coverage)\b[^`]*(?:`|$)/g, "")
      .replace(/`brief-source (\S+) \d+ (\S+)`/g, "$1 · $2")
      .replace(/`brief-live ([^`]+)`/g, "$1 (provisional)")
      .replace(/\n{3,}/g, "\n\n").trim();
  }

  function decorate(body) {
    if (!window.RichBriefThread?.()) return;
    const sources = [], intervals = [], checks = [];
    for (const code of body.querySelectorAll("code.tl-md-code")) {
      const text = code.textContent;
      if (text.startsWith("brief-calendar ")) calendarCard(code,text.slice(15));
      else if (text.startsWith("brief-quote ")) quote(code,text.slice(12));
      else if (text === "brief-job") { code.className = "rb-job"; code.hidden = true; }
      else if (text.startsWith("brief-watch ")) proposal(code, "draft", text.slice(12));
      else if (text === "brief-event") proposal(code, "event", "");
      else if (text.startsWith("brief-source ")) {
        const source = window.RichTimeline.meetingSource(text.replace("brief-source ", "meeting-source "));
        if (source) checks.push(sourceCard(code, source, body.dataset.sourceTurn));
      } else if (text.startsWith("brief-live ")) {
        const source = liveSource(code,text.slice(11));
        if (source) sources.push(source);
      } else if (text.startsWith("brief-coverage ")) {
        intervals.push([code,text.slice(15)]);
      }
    }
    for (const [code,text] of intervals) coverage(code,text,sources);
    if (body.querySelector(".rb-source,.rb-coverage")) body.classList.add("rb-answer");
    if (checks.length > 1 && !body.querySelector(".rb-live,.rb-card,.rb-coverage,.rb-job")) datedPassages(body, checks);
  }

  // For the page's own suite: the clock's spelling.
  window.RichMeetingNotes = { clock, retrySlot, decorate, copyText, jobs, refreshChecks, recording: () => audioBusy(st) };
})();
