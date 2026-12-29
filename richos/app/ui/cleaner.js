/* RichCleaner's native window and nonactivating panel. Every state comes from the owner. */
(function () {
  "use strict";
  const native = window.__TAURI__;
  if (!native || !native.core) return;
  const call = (name, args) => native.core.invoke(name, args || {});
  const params = new URLSearchParams(location.search);
  const panel = params.has("panel");
  let editTarget = params.get("edit");
  const root = document.getElementById("cleaner-root");
  const esc = value => String(value == null ? "" : value).replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[c]);
  const name = entry => String(entry.path || "").split("/").pop();
  let status = {}, operation = {}, entries = [], waiting = [], selected = null, next = null, query = "", generation = 0, loading = false, reload = false, detailGeneration = 0;
  let shownId = 0;
  const opening = new Set(), downloading = new Set(), prefetched = new Set();
  // Round 140.1's marks, inline (the panel and the window fetch nothing).
  const G = {
    spin: '<svg class="kd-spin" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6" fill="none" stroke="currentColor" stroke-opacity=".3" stroke-width="2"/><path d="M8 2a6 6 0 0 1 6 6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
    cloud: '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M6 15.5h8.2a3.3 3.3 0 0 0 .4-6.6A4.6 4.6 0 0 0 5.8 8 3.8 3.8 0 0 0 6 15.5z" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M10 9v5m-2-2 2 2 2-2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    check: '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M4.5 10.5l3.5 3.5 7.5-8" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    bang: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M10 5.8v5.2" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="10" cy="14" r="1.2" fill="currentColor"/></svg>',
    info: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="10" cy="6.2" r="1.2" fill="currentColor"/><path d="M10 9v5.4" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
    mic: '<svg viewBox="0 0 20 20" aria-hidden="true"><rect x="7.2" y="2.5" width="5.6" height="9.5" rx="2.8" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M4.5 9.5a5.5 5.5 0 0 0 11 0M10 15v2.5" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg>',
    micOff: '<svg viewBox="0 0 20 20" aria-hidden="true"><rect x="7.2" y="2.5" width="5.6" height="9.5" rx="2.8" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M4.5 9.5a5.5 5.5 0 0 0 11 0M10 15v2.5M3.5 3.5l13 13" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg>',
    pause: '<svg viewBox="0 0 16 16" aria-hidden="true"><rect x="4" y="3" width="2.6" height="10" rx="1" fill="currentColor"/><rect x="9.4" y="3" width="2.6" height="10" rx="1" fill="currentColor"/></svg>',
  };
  const CLOSE = '<button type="button" class="kd-close" data-action="dismiss" aria-label="Close"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 3.5l9 9m0-9l-9 9" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg></button>';
  const MARK = '<span class="rf-mark"><img src="assets/app-icons/richcleaner-128.png" alt=""></span>';
  const kcap = key => `<kbd class="dov-kcap">F${esc(key)}</kbd>`;
  const button = (action, text, id, cls) => `<button type="button" class="${cls || "rf-quiet"}" data-action="${action}"${id ? ` data-id="${esc(id)}"` : ""}>${esc(text)}</button>`;
  // Round 140.1 rule 3: while macOS still fetches the contents, Open keeps its place with a small
  // turning ring and one short word, and cannot be pressed again. It never says where they come from.
  const openButton = id => downloading.has(id)
    ? `<button type="button" class="rf-open is-busy" aria-disabled="true" data-action="open" data-id="${esc(id)}">${G.spin}Opening…</button>`
    : button("open", "Open", id, "rf-open");
  function icon(entry) { const ext = name(entry).split(".").pop().toUpperCase().slice(0,5); return `<svg class="fico" viewBox="0 0 40 48" width="44" height="52" aria-hidden="true"><path d="M6 1h19l10 10v36H6z" fill="var(--surface)" stroke="var(--line-control)"/><path d="M25 1v10h10" fill="var(--gold)"/><text x="20" y="38" text-anchor="middle" font-family="var(--font)" font-size="9" fill="var(--ink)">${esc(ext)}</text></svg>`; }
  // Round 140.1 rules 6 and 11: something to tell is said inside the panel or as a quiet row
  // under the window's title bar, never as a box above either.
  function tell(error) {
    const text = String(error);
    if (panel) {
      const stage = root.querySelector(".rf-stage");
      if (stage) {
        let line = stage.querySelector(".kd-now.is-told");
        if (!line) { line = document.createElement("p"); line.className = "kd-now is-told"; line.setAttribute("role", "status"); stage.append(line); }
        line.innerHTML = `${G.info}<span>${esc(text)}</span>`;
        return;
      }
    }
    notice(text);
  }
  function notice(text) {
    const win = root.querySelector(".rf-win");
    let row = document.getElementById("cleaner-notice");
    if (!row) {
      row = document.createElement("div");
      row.id = "cleaner-notice";
      row.className = "kd-notice";
      row.setAttribute("role", "status");
      if (win) { win.querySelector(".rf-win-bar").after(row); win.classList.add("has-notice"); }
      else root.prepend(row);
    }
    row.innerHTML = `${G.info}<p>${esc(text)}</p>${button("notice-ok", "OK")}`;
  }
  function noteMode(e) {return e.projection.mode==="embedded" ? "Note inside the file: current" : e.projection.mode==="older" ? "Note saved in RichOS. The note inside the file is older" : `Note saved in RichOS only. ${e.projection.reason || ""}`;}
  function actions(e) {return openButton(e.id)+button("reveal","Show in Folder",e.id)+(e.undo ? button("undo","Undo filing",e.id) : "")+button("edit-focus","Edit note",e.id);}
  // The capture problems that are not round 140.1's, as the app says them.
  const captureProblems = new Map([
    ["no-text-box", "RichCleaner couldn't write down the note. Try again."],
    ["could-not-write", "RichCleaner couldn't write down the note. Try again."],
    ["no-accessibility", "Allow RichScribe in Accessibility settings, then try again."],
    ["voice-still-listening", "Voice mode is still listening. Try again when it stops."],
  ]);
  // Round 140.1 rule 4: what happened in a few words (RichScribe's own), then what to do with the key
  // drawn as a key, and only a button that fixes it. Nothing was saved and the file stays where it is.
  const PROBLEMS = {
    "no-sound": {label: "I can't hear anything", sub: (key, input) => `Check that ${input ? esc(input) : "your microphone"} is on, then tap ${kcap(key)} and talk.`, acts: () => button("sound", "Sound settings"), glyph: G.micOff},
    "did-not-catch": {label: "I didn't catch anything", sub: key => `Tap ${kcap(key)} and say your note again.`, acts: () => "", glyph: G.mic},
    "no-microphone": {label: "I need the microphone to hear you", sub: key => `Allow RichOS to use the microphone, then tap ${kcap(key)} and talk.`, acts: () => button("allow-mic", "Allow microphone", null, "rf-open"), glyph: G.micOff},
    "model-missing": {label: "The voice AI is still downloading", sub: key => `Try again in a few minutes: tap ${kcap(key)} and talk.`, acts: () => "", glyph: G.cloud},
  };
  const nowLine = (glyph, text) => `<p class="kd-now" role="status">${glyph}<span>${esc(text)}</span></p>`;
  const moveChoices = [
    ["now", "Move now"], ["hours", "In 3 hours"], ["day", "In 1 day"],
    ["week", "In 1 week"], ["month", "In 1 month"], ["never", "Never"],
  ];
  function when(dueAt) {
    const date = new Date(dueAt), today = new Date(), day = new Date(date);
    today.setHours(12, 0, 0, 0);
    day.setHours(12, 0, 0, 0);
    const days = Math.round((day - today) / 86400000);
    if (days < 0 || days >= 7) {
      return date.toLocaleDateString(undefined, {weekday:"long", month:"long", day:"numeric"});
    }
    const label = days === 0 ? "today" : days === 1 ? "tomorrow" : date.toLocaleDateString(undefined, {weekday:"long"});
    return label + " at " + date.toLocaleTimeString(undefined, {hour:"numeric", minute:"2-digit"});
  }
  function moveButtons(choice, id, action) {
    return `<div class="kd-seg" role="group" aria-label="When it moves out of sight">${moveChoices.map(([value, label]) =>
      `<button type="button" class="${value === choice ? "is-gold" : ""}" aria-pressed="${value === choice}" data-action="${action || "move-time"}:${value}" data-id="${esc(id)}">${label}</button>`
    ).join("")}</div>`;
  }
  function listeningLine(view) {
    const next = view.moveTime === "never" ? "It stays on your Desktop."
      : view.moveAt ? `It stays on your Desktop until ${when(view.moveAt)}.`
      : "It moves out of sight right away.";
    return `Tap F${view.key || status.key || 1} to finish. ${next}`;
  }
  const folderOf = scheduled => scheduled?.destination?.Inbox ? "Inbox" : scheduled?.destination?.Category?.folder;
  // Why a file was not moved, in round 140.1's words (rule 7). A legacy failed move reads as missing.
  function notMovedOf(e) {
    if (e.notMoved === "different-file") return {chip:"Not moved", head:"A different file has its name now",
      text:"RichCleaner never moves a file it doesn't recognize, so it left your Desktop alone. Your note is kept below. If the file you described is somewhere else, show RichCleaner where it is."};
    if (e.notMoved === "refused") return {chip:"Couldn't move", head:"RichCleaner couldn't move it", place:true,
      text:"It's still on your Desktop, but macOS didn't let RichCleaner move it. RichCleaner tries again in a minute."};
    if (e.notMoved === "missing" || e.scheduled?.failed) return {chip:"Couldn't move", head:"RichCleaner couldn't find it",
      text:"It's no longer on your Desktop. If you moved or deleted it yourself, there's nothing to do. If not, show RichCleaner where it is."};
    return null;
  }
  function moveChip(scheduled) {
    return scheduled.dueAt ? `Moves ${when(scheduled.dueAt)}` : "Stays on your Desktop";
  }
  const chip = (text, warn) => `<span class="rf-chip${warn ? " is-warn" : ""}">${warn ? G.bang : ""}${esc(text)}</span>`;
  function stageOf(entry) {
    if (entry.notMoved) return "not-moved";
    if (entry.scheduled) return "scheduled";
    return entry.phase === "filed" ? (entry.inbox ? "inbox" : "filed") : "draft";
  }
  function batchSummary(result, folder) {
    const files = count => `${count} ${count === 1 ? "file" : "files"}`;
    return [
      result.filed && `${files(result.filed)} filed to ${folder}`,
      result.inbox && `${files(result.inbox)} in Inbox`,
      result.draft && `${files(result.draft)} left in place`,
      result.scheduled && `${files(result.scheduled)} still on your Desktop`,
      result.skipped && `${files(result.skipped)} handled separately`,
      result.failed && `${files(result.failed)} ${result.failed === 1 ? "needs" : "need"} attention`,
    ].filter(Boolean).join(". ");
  }
  function selectedNames(names) {
    const visible = names.slice(0,2).map(name=>{
      const characters = Array.from(name);
      return characters.length <= 32 ? name : characters.slice(0,20).join("")+"…"+characters.slice(-11).join("");
    }).join(", ");
    return names.length > 2 ? `${visible} and ${names.length-2} more` : visible;
  }
  // Round 140.1 rule 0: every panel that is not at work can be dismissed (the close button, Escape)
  // and leaves by itself after 5 seconds (10 for a problem) unless the pointer rests on it.
  const AT_WORK = ["listening","checking","writing","choosing","filing","saved","inbox-pending"];
  const closable = stage => !AT_WORK.includes(stage);
  function prefetch(id) {
    if (!id || prefetched.has(id)) return;
    prefetched.add(id);
    call("cleaner_prefetch", {id}).catch(() => prefetched.delete(id));
  }
  function paintPanel(view) {
    operation=view;
    if(view.shown)shownId=view.shown;
    if(view.quiet)return;
    if (view.stage==="idle") { root.innerHTML="";return; }
    const e=view.entry, f=e || view.file;
    const stage=view.stage, listening = stage === "listening";
    const batch = view.batch;
    const selection = batch?.names;
    const key = view.key || status.key || 1;
    const texts={busy:"Still sorting the previous file",checking:"Checking the file…",listening:"Listening",writing:"Writing it down…",saved:"Note saved",choosing:"Choosing a folder…",filing:`Filing to ${view.folder || "your folder"}…`,filed:`Filed to ${e ? e.folder : "your folder"}`,"inbox-pending":"Safely stored in Inbox",inbox:"Stored in Inbox",draft:"Note saved, not filed",canceled:"Canceled",error:"Couldn't complete it"};
    if(batch){
      texts.busy="Still sorting the previous selection";
      texts.checking=`Checking ${batch.total} files…`;
      texts["inbox-pending"]=`${view.batchStored} of ${batch.total} files in Inbox`;
      if(view.batchResult)texts["batch-result"]=batchSummary(view.batchResult,view.folder);
    }
    let orb = listening ? "●" : ["filed","saved","inbox-pending","inbox","scheduled"].includes(stage) ? "✓" : "";
    let problem = false, now = "", list = "", kd = "", noteLabel = view.cleaned ? "Your note, cleaned up" : "Your note", sub = view.message || "", controls = "";
    let label = texts[stage] || stage;
    const capture = stage === "error" && !e && !view.noteSaved && PROBLEMS[view.message];
    const batchWaiting = view.batchResult?.scheduled;
    const sameBatchTime = batchWaiting > 0 && batchWaiting === batch?.total && (view.moveAt || view.moveTime === "never");
    const single = stage !== "filing" && e?.scheduled && !e.notMoved ? e.scheduled : null;
    if(listening) controls=button("finish","Done",view.id,"dov-btn")+button("cancel","Cancel",view.id);
    else if(["checking","writing","choosing"].includes(stage)) controls=button("cancel","Cancel",view.id);
    else if(e && ["filed","inbox","inbox-pending","draft","error","busy"].includes(stage)) controls=actions(e)+button("library","Recent files");
    if(stage==="error" && (!e || view.needsFilingFolder)) controls=button("settings","RichCleaner settings")+button("library","Recent files");
    if(batch && ["inbox-pending","busy","batch-result"].includes(stage))controls=button("library","Recent files");
    if (stage === "error") sub = captureProblems.get(sub) || sub;
    if (capture) {
      problem = true;
      orb = capture.glyph;
      label = capture.label;
      sub = null;
      controls = capture.acts();
      now = nowLine(G.info, "Nothing was saved and the file stays where it is.");
    } else if (stage === "not-moved" && e) {
      // Round 140.1 rules 6 and 7: Move it now that did not move tells it in the panel itself.
      problem = true;
      orb = G.bang;
      if (e.notMoved === "different-file") {
        label = "Not moved: this is a different file now";
        sub = "A different file now has this name, so RichCleaner left it on your Desktop. Your note is kept in Recent files.";
        controls = button("show-place","Show on Desktop",e.id) + button("library","Recent files");
      } else if (e.notMoved === "refused") {
        label = "Not moved";
        sub = "macOS didn't let RichCleaner move it, so it stays on your Desktop. RichCleaner tries again in a minute.";
        controls = button("show-place","Show on Desktop",e.id) + button("library","Recent files");
      } else {
        label = "Not moved";
        sub = "It's no longer on your Desktop. If you moved or deleted it yourself, there's nothing to do.";
        controls = button("locate","Locate original",e.id) + button("library","Recent files");
      }
    } else if (view.already && (single || e && stage === "draft")) {
      // Round 140.1 rule 10: the key on a file already described. One back on the Desktop without
      // a time (after Undo filing) stays there until a choice is picked: that is Never, in gold.
      const time = single || {choice:"never", dueAt:null};
      orb = "✓";
      label = "You already described this file";
      const folder = folderOf(time) || view.moveFolder || "your folder";
      sub = (time.dueAt ? `It moves to ${folder} ${when(time.dueAt)}.` : "RichCleaner does not move it.")
        + " Choose another time below or Edit note to change what you said.";
      controls = openButton(e.id) + button("edit-focus","Edit note",e.id) + button("library","Recent files");
      noteLabel = "Your note";
      kd = `<div class="kd">${moveButtons(time.choice, e.id, "set-time")}</div>`;
    } else if (single) {
      label = single.dueAt ? `Note saved. On your Desktop until ${when(single.dueAt)}` : "Note saved. It stays on your Desktop";
      sub = single.dueAt ? `Then RichCleaner moves it to ${folderOf(single) || view.moveFolder || "your folder"}.` : "RichCleaner does not move it. You can change that in Recent files.";
      controls = openButton(e.id) + button("move-it-now","Move it now",e.id) + button("edit-focus","Edit note",e.id) + button("library","Recent files");
    } else if (stage !== "filing" && batch && sameBatchTime) {
      // Round 140.1 rule 9: several files use plural words and count.
      const n = batch.total;
      label = view.moveAt ? `Note saved. All ${n} stay on your Desktop until ${when(view.moveAt)}` : `Note saved. All ${n} stay on your Desktop`;
      sub = view.moveAt ? `Then RichCleaner moves them to ${view.moveFolder || view.folder || "your folder"}.` : "RichCleaner does not move them. You can change that in Recent files.";
      orb = "✓";
      controls = button("move-batch-now","Move them now",view.id) + button("library","Recent files");
    } else if (stage !== "filing" && batch && view.batchFiles) {
      // After Move them now, one file was not moved: say which, and what happened to each.
      const missed = view.batchFiles.filter(file => file.state !== "done");
      problem = true;
      orb = G.bang;
      label = `${batch.total - missed.length} of ${batch.total} moved to ${view.moveFolder || view.folder || "your folder"}`;
      // What happened, in the words for that kind of file (review of round 140.1).
      const kinds = new Set(missed.map(file => file.kind));
      sub = missed.length === 1 && missed[0].kind === "different-file"
        ? `A different file now has the name ${missed[0].name}, so RichCleaner left it on your Desktop.`
        : missed.length === 1 && missed[0].kind === "refused"
        ? `macOS didn't let RichCleaner move ${missed[0].name}, so it stays on your Desktop.`
        : missed.length === 1
        ? `${missed[0].name} is no longer on your Desktop, so it wasn't moved. If you moved or deleted it yourself, there's nothing to do.`
        : kinds.size === 1 && kinds.has("missing")
        ? `${missed.length} files are no longer on your Desktop, so they weren't moved. If you moved or deleted them yourself, there's nothing to do.`
        : `${missed.length} files weren't moved. What happened to each is below.`;
      controls = (missed[0].kind === "missing" ? button("locate","Locate original",missed[0].id) : button("show-place","Show on Desktop",missed[0].id)) + button("library","Recent files");
      list = `<ul class="kd-files" aria-label="What happened to each file">${view.batchFiles.map(file =>
        `<li class="is-${file.state}">${file.state === "done" ? G.check : G.bang}<span class="kd-f-name">${esc(file.name)}</span><span class="kd-f-what">${esc(file.what)}</span></li>`).join("")}</ul>`;
    } else if (stage !== "filing" && batchWaiting) {
      controls = button("move-batch-now", batchWaiting > 1 ? "Move them now" : "Move it now", view.id) + button("library","Recent files");
    }
    if(listening) sub=listeningLine(view);
    if(stage==="choosing") sub=batch ? "Cancel keeps the note and leaves the files where they are." : "Cancel keeps the note and leaves the file where it is.";
    if(view.batchResult?.localNote && !view.batchFiles && !sameBatchTime) {
      const count = view.batchResult.localNote;
      sub = `The note is saved in RichOS only for ${count} ${count === 1 ? "file" : "files"}. See Recent files for details.`;
    }
    const finished = closable(stage);
    const fileRow = f || selection ? `<div class="rf-file"><span class="rf-thumb">${icon(f || {path:"FILES"})}</span><div class="rf-ident"><div class="rf-name">${esc(batch ? `${batch.total} Desktop files` : f.name || name(f))}</div><div class="rf-where" title="${esc(selection ? selection.join(", ") : f.path)}">${esc(selection ? selectedNames(selection) : f.path)}</div></div>${finished ? `<span class="kd-corner">${MARK}${CLOSE}</span>` : MARK}</div>` : (finished ? `<div class="kd-corner kd-solo">${MARK}${CLOSE}</div>` : "");
    const subHtml = sub ? (capture ? capture.sub(key, view.input) : esc(sub)) : (capture ? capture.sub(key, view.input) : "");
    const showMode = e && !e.noteLater && (["filed","inbox","inbox-pending"].includes(stage) || stage === "scheduled" && single && !view.already);
    root.innerHTML=`<section class="rf-panel ${listening ? "is-listen" : ""}${problem ? " is-problem" : ""}" aria-label="RichCleaner capture">
      ${fileRow}
      ${listening ? '<div class="dhx-top" aria-live="off"><span class="dhx-tag">Preview</span><span class="dhx-words"></span></div>' : ""}
      <div class="rf-stage"><span class="dh-orb" aria-hidden="true">${orb}</span>
      <strong class="dh-label" role="status">${esc(label)}</strong>${listening ? '<span class="dh-meter" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>' : ""}
      ${subHtml ? `<p class="rf-sub">${subHtml}</p>` : ""}${controls ? `<div class="rf-acts is-row">${controls}</div>` : ""}${now}</div>
      ${list}
      ${view.noteSaved && (e || view.batchNote) ? `<div class="rf-note"><span class="rf-note-k">${noteLabel}</span>${esc(e?.note || view.batchNote)}</div>` : ""}
      ${showMode ? `<p class="rf-sub">${esc(noteMode(e))}</p>` : ""}
      ${["checking","writing","choosing","filing"].includes(stage) ? '<div class="rf-bar" aria-hidden="true"></div>' : ""}
      ${listening ? `<div class="kd">${moveButtons(view.moveTime || "now", view.id)}<kbd class="dov-kcap">space</kbd></div>` : kd}
      </section>`;
    if (finished) {
      call("cleaner_panel_leave", {shown: shownId, seconds: problem || stage === "error" ? 10 : 5}).catch(() => {});
      if (e) prefetch(e.id);
    } else if (stage === "filing") {
      // Move it now at work: the panel stays until its result is shown (review of round 140.1).
      call("cleaner_panel_busy", {shown: shownId}).catch(() => {});
    }
  }
  function refreshBatchResult(shown, entries) {
    const total = shown.batch.total;
    const batchResult = {filed:0, inbox:0, draft:0, skipped:Math.max(0, total - entries.length),
      failed:0, localNote:0, scheduled:0};
    const times = new Set();
    let missed = 0;
    for (const entry of entries) {
      if (entry.notMoved) {
        batchResult.failed++;
        missed++;
      } else if (entry.scheduled) {
        batchResult.scheduled++;
        times.add(entry.scheduled.dueAt ?? null);
      } else if (entry.phase === "filed") {
        batchResult[entry.inbox ? "inbox" : "filed"]++;
        if (entry.projection.mode !== "embedded" && !entry.noteLater) batchResult.localNote++;
      } else {
        batchResult[entry.problem ? "failed" : "draft"]++;
      }
    }
    const sameTime = !missed && times.size === 1;
    const moveAt = sameTime ? times.values().next().value : null;
    const folder = shown.moveFolder || shown.folder;
    // Every file either moved or was not found: one row per file says which.
    // In the order the files were selected, as the panel's file row lists them.
    const order = shown.batch.names || [];
    const rank = entry => { const at = order.indexOf(name({path:entry.original || entry.path})); return at < 0 ? order.length : at; };
    const batchFiles = missed && !batchResult.scheduled ? [...entries].sort((x, y) => rank(x) - rank(y)).map(entry => ({id:entry.id, name:name(entry), kind:entry.notMoved,
      state: entry.phase === "filed" && !entry.scheduled ? "done" : "warn",
      what: entry.phase === "filed" && !entry.scheduled ? `Moved to ${entry.folder || folder}` : entry.notMoved === "missing" ? "Not found" : "Not moved"})) : null;
    paintPanel({...shown, stage:"batch-result", batchResult, batchFiles, moveAt, folder,
      moveTime:sameTime && moveAt === null ? "never" : null, message:null});
  }

  let panelRefresh = 0;
  async function refreshScheduledCapture(force) {
    const shown = operation;
    const batch = shown.batch && (force || shown.batchResult?.scheduled > 0);
    if (!batch && !shown.entry?.scheduled) return;
    const revision = ++panelRefresh;
    // A note removed from RichCleaner meanwhile has no details: the panel keeps what it shows
    // (Edit note then opens the window's quiet row), never the lookup's own error text.
    const detail = await call("cleaner_details", batch ? {id:shown.id,batch:true} : {id:shown.entry.id}).catch(() => null);
    if (!detail || revision !== panelRefresh || shown !== operation) return;
    if (batch) {
      refreshBatchResult(shown, detail.entries);
      return;
    }
    const {entry} = detail;
    if (!entry) return;
    paintPanel({...shown, stage:stageOf(entry), entry, message:null, already: shown.already && !!entry.scheduled});
  }
  function paintList(total, detail) {
    const list=document.getElementById("cleaner-list");
    const pending = query.trim() ? [] : waiting;
    const recent = query.trim() ? entries : entries.filter(entry => !entry.scheduled);
    const heading = (label, count, second = false) => `<div class="rf-list-head${second ? " kd-second" : ""}"><b>${label}</b><span>${count} ${count===1 ? "file" : "files"}</span></div>`;
    const meta = e => {
      const why = notMovedOf(e);
      if (why) return chip(why.chip, true);
      if (e.scheduled) return chip(moveChip(e.scheduled));
      return `${esc(e.folder || "Not filed")} · ${esc(new Date(e.updated).toLocaleString())}${e.pendingSort ? '<span class="rf-chip">In Inbox · sorting</span>' : e.phase==="draft" ? '<span class="rf-chip">Not filed</span>' : e.inbox ? '<span class="rf-chip">Inbox</span>' : ""}`;
    };
    const row = e => {
      const fileName = name(e);
      return `<button type="button" role="option" aria-selected="${selected===e.id}" class="rf-row" data-select="${esc(e.id)}"><span class="rf-ico">${icon(e)}</span><span class="rf-row-text"><span class="rf-nm" title="${esc(fileName)}"><span class="h">${esc(fileName.slice(0,-15))}</span><span class="t">${esc(fileName.slice(-15))}</span></span><span class="rf-row-note">${esc(e.note)}</span><span class="rf-row-meta">${meta(e)}</span></span></button>`;
    };
    list.innerHTML = (pending.length ? heading("Still on your Desktop", pending.length) + pending.map(row).join("") : "")
      + heading(query.trim() ? "Search results" : "Recent files", Math.max(0,total-pending.length), pending.length > 0)
      + recent.map(row).join("");
    const count=Number(total)||0;files=query.trim() ? Math.max(files,count) : count;
    list.closest(".rf-win-body").classList.toggle("is-alone",!entries.length);
    searchReady();
    // Round 145: with nothing filed the window says where RichCleaner is (not set up, off, or on
    // and waiting for the first file); a search that finds nothing says so in the app's own words.
    if(!entries.length && !query.trim()) {list.innerHTML=emptyState();selected=null;paintDetails();return;}
    if(!entries.length) {list.innerHTML+=`<div class="rf-empty"><img src="assets/app-icons/richcleaner-128.png" alt=""><h3>No matching files</h3><p>Try a different filename or words from your note.</p></div>`;selected=null;paintDetails();return;}
    if(!selected || !entries.some(e=>e.id===selected)) selected=(pending[0] || entries[0]).id;
    for(const row of list.querySelectorAll("[data-select]")) row.setAttribute("aria-selected",String(row.dataset.select===selected));paintDetails(detail);
  }
  function paintDetails(verified) {
    const detail=document.getElementById("cleaner-details");const e=entries.find(e=>e.id===selected);
    detail.hidden=!e;if(!e)return;
    // Round 140.1 rule 2: a row selected in the window asks macOS for its contents.
    prefetch(e.id);
    const top=`<button type="button" class="cs-back" data-action="back">${G.back}All files</button><div class="rf-det-top"><span class="rf-det-thumb">${icon(e)}</span><div><h2 class="rf-det-name">${esc(name(e))}</h2><div class="rf-det-kind">${esc(e.identity.size.toLocaleString())} bytes</div></div></div>`;
    const note=`<section class="rf-sec"><div class="rf-sec-h"><label class="rf-sec-t" for="cleaner-note">Your note</label><span class="rf-sec-s" id="cleaner-save-state" role="status">Saved</span></div><textarea id="cleaner-note" class="rf-edit" data-id="${esc(e.id)}">${esc(e.note)}</textarea><p>Type or click in the box and tap F${status.key || 1} to say it.</p></section>`;
    const remove=`${button("remove","Remove from RichCleaner",e.id,"rf-remove")}<p class="rf-remove-why">The file stays exactly where it is.</p>`;
    const why=notMovedOf(e);
    if(why){
      // Round 140.1 rule 7: not moved, in the attention ink, why in one serif line, what to do.
      // A file that cannot move gets no six choices.
      detail.innerHTML=`${top}<section class="rf-sec"><h3 class="rf-sec-t">Not moved</h3><p class="kd-when is-warn">${esc(why.head)}</p><p class="kd-why">${esc(why.text)}</p><div class="rf-det-acts">${why.place ? button("show-place","Show on Desktop",e.id,"rf-open") : button("locate","Locate original",e.id,"rf-open")}</div></section>${note}${remove}`;
    }else if(e.scheduled){
      // Round 140.1 rule 12: a waiting file's details as round 140 drew them.
      const folder=folderOf(e.scheduled) || "your folder";
      detail.innerHTML=`${top}<div class="rf-det-acts">${verified?.available ? openButton(e.id)+button("reveal","Show on Desktop",e.id) : button("locate","Locate original",e.id)}</div>
        <section class="rf-sec"><h3 class="rf-sec-t">Still on your Desktop</h3><p class="kd-when">${esc(moveChip(e.scheduled))}</p><p>${esc(e.scheduled.dueAt ? `Then RichCleaner moves it to ${folder}.` : "RichCleaner does not move it.")} To change that, choose again:</p>${moveButtons(e.scheduled.choice, e.id)}</section>
        ${note}${remove}`;
    }else{
      detail.innerHTML=`${top}
      <div class="rf-det-acts">${verified?.available ? openButton(e.id)+button("reveal","Show in Folder",e.id) : button("locate","Locate original",e.id)}</div>
      <section class="rf-sec"><h3 class="rf-sec-t">Where it is</h3><p class="rf-path">${esc(e.path)}</p>${e.noteLater ? "" : `<p>${esc(noteMode(e))}</p>`}${e.problem ? `<p class="rf-error">${esc(e.problem)}</p>` : ""}</section>
      ${note}
      <section class="rf-sec"><h3 class="rf-sec-t">Filing</h3><p>Changing the note does not move the file. File again asks RichCleaner to choose a folder using this note.</p><div class="rf-det-acts">${button("file-again","File again",e.id)}${e.undo ? button("undo","Undo filing",e.id) : ""}</div></section>
      ${remove}`;
    }
    if(!verified){const version=++detailGeneration;call("cleaner_details",{id:e.id}).then(answer=>{if(version!==detailGeneration || selected!==e.id)return;const index=entries.findIndex(item=>item.id===e.id);if(index>=0)entries[index]=answer.entry;const field=document.getElementById("cleaner-note");if(field?.matches(":focus") || field?.value!==e.note)return;paintDetails(answer);}).catch(tell);}

  }
  async function load(more) {
    if(loading){if(!more)reload=true;return;}
    loading=true;
    const id=generation, target=more ? null : editTarget;
    try {
      const [answer,view,detail,scribeView]=await Promise.all([
        call("cleaner_list",{query,offset:more ? next || 0 : 0}),
        more ? null : call("cleaner_status").catch(()=>null),
        // Round 140.1 rule 11: a note that is no longer here opens the window with a quiet row.
        target ? call("cleaner_details",{id:target}).catch(()=>({gone:true})) : null,
        more ? undefined : call("dictation_status").catch(()=>null),
      ]);
      if(view)status=view;
      if(scribeView!==undefined)scribe=scribeView;
      if(id!==generation)return;
      if(saveBusy || dirty() || !target && document.activeElement?.id==="cleaner-note"){
        deferredRefresh=true;
        return;
      }
      if(!more)waiting=answer.waiting || [];
      const seen=new Set(more ? entries.map(e=>e.id) : waiting.map(e=>e.id));
      entries=(more ? entries : waiting).concat(answer.entries.filter(e=>!seen.has(e.id)));
      next=answer.next;
      const found=detail && !detail.gone && detail.entry?.id===target ? detail : null;
      if(detail && !found){
        editTarget=null;
        notice("That note isn't in RichCleaner anymore, so there is nothing to edit. It may have been removed.");
      }
      if(found){
        const entry=found.entry;
        const index=entries.findIndex(e=>e.id===target);
        if(index<0)entries.unshift(entry);else entries[index]=entry;
        const waitingIndex=waiting.findIndex(e=>e.id===target);
        if(entry.scheduled){
          if(waitingIndex<0)waiting.unshift(entry);else waiting[waitingIndex]=entry;
        }else if(waitingIndex>=0)waiting.splice(waitingIndex,1);
        selected=target;
        // Edit note opens the note itself, in a narrow window too (its details over the list).
        showDetails(true);
        editTarget=null;
      }
      paintList(answer.total,found);
      paintState();
      if(found)document.getElementById("cleaner-note")?.focus();
      if(!booted){booted=true;if(params.has("sheet") || !now().ever)openSheet();}
    } catch(e) {
      if(id===generation){if(target)editTarget=null;tell(e);}
    } finally {
      loading=false;
      if(reload){reload=false;load(false);}
    }
  }
  async function openNote(id) {
    const search=document.getElementById("cleaner-search");
    if(!search){editTarget=id;return;}
    if(document.getElementById("cleaner-note")?.dataset.id===id){
      document.getElementById("cleaner-note").focus();
      return;
    }
    await flushEdits();
    editTarget=id;
    search.value=query="";
    generation++;
    await load(false);
  }
  // ---- ROUND 145: the window from the click on the rail ------------------------------------------
  // Everything about RichCleaner happens in this window (rule 1): its state beside its name, one row
  // under the title bar while something needs the user, and its setup and settings as a sheet that
  // hangs from the title bar. RichScribe's state comes from `dictation_status`.
  let scribe=null, files=0, booted=false, sheetOpen=false, sheetMode="setup", keysOpen=false, told=null, refused=null;
  let micWait=null, axWait=null, detailsShown=false, fromArrow=false, settledSheet=false;
  const W = {
    check: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="8.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M6 10.4l2.7 2.7 5.3-5.6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    ring: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="7.5" fill="none" stroke="currentColor" stroke-opacity=".35" stroke-width="2.2"/><path d="M10 2.5a7.5 7.5 0 0 1 7.5 7.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/></svg>',
    x: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 3.5l9 9m0-9l-9 9" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>',
  };
  G.back = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M10 3L5 8l5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  const ICON = "assets/app-icons/richcleaner-128.png";
  // The three steps, drawn (round 145), with the user's own key.
  const STEP_ART = [
    '<svg viewBox="0 0 72 48" aria-hidden="true"><rect x="4" y="5" width="64" height="38" rx="5" fill="none" stroke="currentColor" stroke-width="1.6"/><g class="g"><rect x="14" y="13" width="18" height="22" rx="3" fill="none" stroke="currentColor" stroke-width="2"/><rect x="38" y="13" width="18" height="22" rx="3" fill="none" stroke="currentColor" stroke-width="2"/></g><path d="M18 20h10M18 25h7M42 20h10M42 25h7" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>',
    '<svg viewBox="0 0 72 48" aria-hidden="true"><rect x="6" y="11" width="28" height="26" rx="5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M6 32h28M14 21h12" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/><g class="g" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M44 20v8M50 15v18M56 18v12M62 22v4"/></g></svg>',
    '<svg viewBox="0 0 72 48" aria-hidden="true"><path d="M8 14h16l4 4h36v24H8z" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"/><g class="g"><circle cx="46" cy="29" r="8" fill="none" stroke="currentColor" stroke-width="2"/><path d="M42.2 29.2l2.6 2.6 5-5.2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></g></svg>',
  ];
  const key = () => (scribe && scribe.key) || status.key || 1;
  const steps = () => `<ol class="cs-steps" aria-label="How it works"><li>${STEP_ART[0]}<span>Select a file on your Desktop. (or multiple files)</span></li><li>${STEP_ART[1]}<span>Tap ${kcap(key())} and say what it is</span></li><li>${STEP_ART[2]}<span>Tap ${kcap(key())} again. RichCleaner will take care of it.</span></li></ol>`;
  // `look` is "gold", "big" (the setup sheet's and the empty window's one button: gold and larger) or nothing.
  const csButton = (action, text, look, extra) => `<button type="button" class="cs-btn${look === "big" ? " is-gold is-big" : look ? " is-gold" : ""}" data-action="${action}"${extra || ""}>${esc(text)}</button>`;
  // The state everyone reads (cleaner-state.js), plus a folder this window was just refused.
  function now() {
    const state = window.RichCleanerState.of(status, scribe, files);
    const needs = refused && !state.needs.includes("folder") ? state.needs.concat("folder") : state.needs;
    return {...state, needs};
  }
  // RichScribe's permissions are this window's to show only when this copy of RichOS asks macOS.
  const asksMac = () => !!scribe && scribe.owner !== "other";
  const scribeOn = () => scribe ? !!scribe.on : !!status.scribeOn;
  const NEXT = {scribe:["scribe-on","Turn on RichScribe"], mic:["allow-mic","Allow microphone"], ax:["allow-ax","Open System Settings"], folder:["folder","Choose a folder"]};

  // One row per thing RichCleaner needs (rule 6): a ready one is one line with a check, a missing one
  // says what it is for and has the button that fixes it. `gold` marks the one gold button in view.
  function needRow(kind, gold) {
    const row = (cls, mark, title, sub, control, extra) => `<li class="cs-row ${cls}"${extra || ""}><span class="cs-mark">${mark}</span><span class="cs-txt"><span class="cs-t">${title}</span>${sub ? `<span class="cs-s">${sub}</span>` : ""}</span>${control ? `<span class="cs-ctl">${control}</span>` : ""}</li>`;
    if (kind === "scribe") {
      if (!scribeOn()) return row("is-warn", G.bang, "RichScribe is off", "RichCleaner hears you through RichScribe.", csButton("scribe-on", "Turn on RichScribe", gold));
      if (!status.voiceReady) return row("is-busy", W.ring, "RichScribe is getting its voice ready", "A one-time download. RichCleaner starts listening when it's done.");
      return row("is-ok", W.check, "RichScribe is on", "");
    }
    if (kind === "mic") {
      if (micWait && micWait.settings) return row("is-busy", W.ring, "Turn on RichOS in System Settings", "Privacy &amp; Security, then Microphone. RichCleaner notices by itself.");
      if (scribe.mic === "asking" || micWait) return row("is-busy", W.ring, "Answer macOS", "macOS is asking if RichOS may use the microphone.");
      if (scribe.mic !== "allowed") return row("is-warn", G.bang, "Microphone not allowed", "So RichCleaner can hear what you say.", csButton("allow-mic", "Allow microphone", gold));
      return row("is-ok", W.check, "Microphone allowed", "");
    }
    if (kind === "ax") {
      if (axWait) return row("is-busy", W.ring, "Turn on RichOS in System Settings", "Privacy &amp; Security, then Accessibility. RichCleaner notices by itself.");
      if (scribe.ax !== "allowed") return row("is-warn", G.bang, "Accessibility not allowed", "So RichCleaner can see which Desktop files you selected.", csButton("allow-ax", "Open System Settings", gold));
      return row("is-ok", W.check, "Accessibility allowed", "");
    }
    // The folder must be on the Desktop's disk (rule 10).
    const name = esc(status.folderName || "Documents/RichCleaner");
    if (refused) return row("is-warn", G.bang, `${esc(refused.folderName)} is on another disk`, refused.disk ? `Choose a folder on ${esc(refused.disk)}, the disk your Desktop is on, so files are moved, never copied.` : "Choose a folder on the disk your Desktop is on, so files are moved, never copied.", csButton("folder", "Choose a folder", gold), ' data-row="folder"');
    if (status.folder === "missing") return row("is-warn", G.bang, `${name} isn't there anymore`, "It was moved, renamed or deleted. Choose where files go.", csButton("folder", "Choose a folder", gold), ' data-row="folder"');
    return row("is-folder", `<img src="${ICON}" alt="">`, name, "Files are sorted into folders inside it. Moved, never copied.", csButton("folder", "Change", gold), ' data-row="folder"');
  }
  const needRows = (kinds, gold) => kinds.filter(kind => kind === "scribe" || kind === "folder" || asksMac()).map(kind => needRow(kind, gold === kind)).join("");

  // The sheet: setup the first time, settings afterwards (rules 3 to 7).
  function sheetHtml() {
    const state = now(), n = state.needs;
    const head = title => `<header class="cs-head"><h2 id="cs-title" class="app-title app-title--window-sheet"><img class="app-title-icon" src="${ICON}" alt=""><span class="app-title-name">${title}</span></h2><button type="button" class="cs-x" data-action="close-sheet" aria-label="Close">${W.x}</button></header>`;
    const toldRow = told ? `<p class="cs-told" role="status">${G.bang}<span>${esc(told)}</span></p>` : "";
    if (sheetMode === "setup") {
      // One gold button that always does the next thing: RichScribe, microphone, Accessibility,
      // folder, then Turn on RichCleaner (rule 4). Nothing waits on the voice download (rule 7).
      const next = NEXT[n[0]];
      const left = n.length === 0 ? (scribeOn() && !status.voiceReady ? "RichScribe is still getting ready. You can turn on now." : "<b>Everything is ready.</b>")
        : n.length === 1 ? "<b>One thing left</b> before you start." : `<b>${["", "One", "Two", "Three", "Four"][n.length]} things left</b> before you start.`;
      return `<div class="cs-sheet" role="dialog" aria-labelledby="cs-title" tabindex="-1">${head("Set up RichCleaner")}
        <div class="cs-body">${steps()}
          <section class="cs-group" data-row="needs"><h3>Before you start</h3><ul class="cs-rows">${needRows(["scribe", "mic", "ax", "folder"], null)}</ul></section>
          ${toldRow}<p class="cs-note">Works while RichOS is running. The file stays on this Mac; its name and your note go to your RichOS model connection to choose a folder.</p></div>
        <footer class="cs-foot"><p>${left}</p>${next ? csButton(next[0], next[1], "big") : csButton("turn-on", "Turn on RichCleaner", "big")}</footer></div>`;
    }
    const on = !!status.enabled, first = n[0];
    const keys = keysOpen ? `<div class="cs-keys" role="group" aria-label="Choose your key">${Array.from({length:19}, (_, i) => `<button type="button" data-action="key" data-k="${i + 1}" aria-pressed="${key() === i + 1}">F${i + 1}</button>`).join("")}<p>Changing it here changes it in RichScribe too.</p></div>` : "";
    const keyRow = `<li class="cs-row no-mark"><span class="cs-txt"><span class="cs-t">Your key</span><span class="cs-s">${kcap(key())} starts and finishes. RichScribe uses the same key.</span></span><span class="cs-ctl">${csButton("keys", keysOpen ? "Cancel" : "Change", false, ` aria-expanded="${keysOpen}"`)}</span>${keys}</li>`;
    const inboxRow = `<li class="cs-row no-mark is-switch"><span class="cs-txt"><span class="cs-t">Clear my Desktop right away</span><span class="cs-s">Files go to the Inbox folder at once, then into their own folder a moment later.</span></span><span class="cs-ctl"><button type="button" class="cs-switch" role="switch" aria-checked="${!!status.inboxFirst}" data-action="inbox" aria-label="Clear my Desktop right away"></button></span></li>`;
    return `<div class="cs-sheet" role="dialog" aria-labelledby="cs-title" tabindex="-1">${head("RichCleaner settings")}
      <div class="cs-body">
        <div class="dict-card${on ? " is-on" : ""}"><span class="dict-spine"></span><div class="dict-card-main"><h3 class="dict-card-title">${on ? "RichCleaner is on" : "RichCleaner is off"}</h3><p class="dict-card-sub">${on ? `Select a file on your Desktop (or multiple files) and tap ${kcap(key())} to file it.` : "Nothing new is filed. Filed files stay where they are."}</p></div><button class="dict-switch" type="button" role="switch" data-action="toggle" aria-checked="${on}" aria-label="RichCleaner"></button></div>
        <section class="cs-group"><h3>How you use it</h3><ul class="cs-rows">${keyRow}${inboxRow}</ul></section>
        <section class="cs-group" data-row="needs"><h3>What RichCleaner needs</h3><ul class="cs-rows">${needRows(["scribe", "mic", "ax"], first)}</ul></section>
        <section class="cs-group" data-row="folder"><h3>Where files go</h3><ul class="cs-rows">${needRows(["folder"], first)}</ul></section>
        ${toldRow}
        <div class="cs-notes">
          <p class="cs-note"><b>What leaves this Mac.</b> The file's name, your note and your folder names go to your RichOS model connection, to choose a folder. The file itself never leaves. RichScribe turns your voice into words on this Mac.</p>
          <p class="cs-note"><b>Only while RichOS is running.</b> Quitting RichOS stops RichCleaner. Filed files stay in their folders.</p>
          <p class="cs-note"><b>Without the key.</b> In Finder, choose Services, then Add spoken note with RichCleaner.</p>
        </div>
      </div>
      <footer class="cs-foot"><p>Changes are saved as you make them.</p>${csButton("close-sheet", "Done", !first)}</footer></div>`;
  }
  // Repaints change the nodes already on screen instead of rebuilding them (rule 7: nothing waits on
  // the voice download). The download announces itself up to 200 times a model and each announcement
  // reads the state again; a button rebuilt between press and release never gets its click. An
  // element whose tag is unchanged is kept, with only its attributes, text and children brought up to date.
  // The markup here carries no style attribute: an inline style is set by code (the sheet's top, below) and kept.
  function fill(node, html) {
    const next = document.createElement("template");
    next.innerHTML = html;
    sync(node, next.content);
  }
  function sync(into, from) {
    const want = [...from.childNodes];
    want.forEach((n, i) => {
      const have = into.childNodes[i];
      if (!have) into.appendChild(n);
      else if (have.nodeName !== n.nodeName) into.replaceChild(n, have);
      else if (n.nodeType === Node.ELEMENT_NODE) {
        for (const a of [...have.attributes]) if (a.name !== "style" && !n.hasAttribute(a.name)) have.removeAttribute(a.name);
        for (const a of n.attributes) if (have.getAttribute(a.name) !== a.value) have.setAttribute(a.name, a.value);
        sync(have, n);
      } else if (have.nodeValue !== n.nodeValue) have.nodeValue = n.nodeValue;
    });
    while (into.childNodes.length > want.length) into.lastChild.remove();
  }
  function paintSheet(scrollTo) {
    const slot = document.getElementById("cleaner-sheet");
    if (!slot) return;
    if (!sheetOpen) { slot.innerHTML = ""; settledSheet = false; return; }
    const before = slot.querySelector(".cs-body"), top = before ? before.scrollTop : 0;
    const focused = document.activeElement && slot.contains(document.activeElement) ? document.activeElement : null;
    const focusKey = focused ? [focused.dataset.action, focused.dataset.k].join(":") : null;
    const settled = settledSheet ? " is-settled" : "";
    fill(slot, `<div class="cs-veil${settled}" data-action="veil"></div>${sheetHtml().replace('class="cs-sheet"', `class="cs-sheet${settled}"`)}`);
    const sheet = slot.querySelector(".cs-sheet"), veil = slot.querySelector(".cs-veil"), body = sheet.querySelector(".cs-body");
    // It hangs from the bottom of the window's title bar and is never taller than the window (rule 3).
    const bar = root.querySelector(".rf-win-bar").offsetHeight;
    sheet.style.top = veil.style.top = bar + "px";
    sheet.style.maxHeight = `calc(100% - ${bar}px - 0.75rem)`;
    if (body !== before) body.scrollTop = top;
    if (scrollTo) { const target = sheet.querySelector(`[data-row="${scrollTo}"]`); if (target) body.scrollTop = target.offsetTop - body.offsetTop - 12; }
    if (focusKey && !slot.contains(document.activeElement)) { const again = [...sheet.querySelectorAll("[data-action]")].find(n => [n.dataset.action, n.dataset.k].join(":") === focusKey); (again || sheet).focus({preventScroll: true}); }
    else if (!settledSheet) sheet.focus({preventScroll: true});
    settledSheet = true;
  }
  function openSheet(scroll) {
    if (!document.getElementById("cleaner-sheet")) return;
    const state = now();
    if (!sheetOpen) { sheetMode = state.ever ? "settings" : "setup"; told = null; keysOpen = false; }
    sheetOpen = true;
    paintState();
    paintSheet(scroll || (sheetMode === "settings" && state.needs.length ? "needs" : null));
  }
  // Closed with the keyboard, focus goes back to the status button that opens it again.
  function closeSheet(keyboard) {
    if (!sheetOpen) return;
    sheetOpen = false; keysOpen = false; told = null; refused = null;
    paintState();
    if (keyboard) document.getElementById("cleaner-state")?.focus({preventScroll: true});
  }
  // The status button beside the name (rule 8) and the row under the title bar (rule 9).
  function paintBar() {
    const node = document.getElementById("cleaner-state");
    if (!node) return;
    const state = now();
    const mark = state.kind === "warn" ? G.bang : state.kind === "busy" ? W.ring : "<i></i>";
    node.className = "cs-state" + (state.kind === "on" ? "" : " is-" + state.kind);
    fill(node, `${mark}<span>${state.label}</span>`);
    node.setAttribute("aria-label", `RichCleaner: ${state.label}. Open settings`);
    node.hidden = false;
    const row = document.getElementById("set-cleaner-state");
    if (row) row.textContent = state.label;
  }
  function paintNeed() {
    if (!document.getElementById("cleaner-list")) return;
    let row = document.getElementById("cleaner-need");
    const state = now();
    // Under an open sheet the row's button is not gold: one gold button in view, and the sheet has it.
    const gold = !sheetOpen;
    const line = (warn, text, control) => {
      if (!row) { row = document.createElement("div"); row.id = "cleaner-need"; row.setAttribute("role", "status"); (document.getElementById("cleaner-notice") || root.querySelector(".rf-win-bar")).after(row); }
      row.className = "kd-notice" + (warn ? " is-warn" : ""); fill(row, `${warn ? G.bang : G.info}<p>${esc(text)}</p>${control || ""}`);
    };
    const first = state.needs[0];
    if (status.enabled && first === "scribe") return line(true, "RichCleaner can't listen: RichScribe is off.", csButton("scribe-on", "Turn on RichScribe", gold));
    if (status.enabled && first === "mic") return line(true, "RichCleaner can't hear you: the microphone isn't allowed.", csButton("allow-mic", "Allow microphone", gold));
    if (status.enabled && first === "ax") return line(true, "RichCleaner can't see your Desktop selection: Accessibility isn't allowed.", csButton("allow-ax", "Open System Settings", gold));
    if (status.enabled && first === "folder" && status.folder === "missing") return line(true, "Your RichCleaner folder isn't there anymore, so new files stay on your Desktop.", csButton("folder", "Choose a folder", gold));
    if (status.enabled && !state.needs.length && !status.voiceReady) return line(false, "RichScribe is getting its voice ready. RichCleaner starts listening when it's done.");
    if (!status.enabled && state.ever && files > 0) return line(false, "RichCleaner is off. Nothing new is filed and everything below stays where it is.", csButton("turn-on", "Turn on"));
    row?.remove();
  }
  // With nothing filed: not set up, off, or on and waiting for the first file.
  function emptyState() {
    const state = now();
    if (!state.ever) return sheetOpen ? "" : `<div class="rf-empty cs-empty"><img src="${ICON}" alt=""><h3>RichCleaner isn't set up yet</h3><p>It takes a minute. Then select a file on your Desktop (or multiple files), say what it is and RichCleaner will take care of it.</p>${csButton("setup", "Set up RichCleaner", "big")}</div>`;
    if (!status.enabled) return `<div class="rf-empty cs-empty"><img src="${ICON}" alt=""><h3>RichCleaner is off</h3><p>Turn it on to file the Desktop files you describe. Your files stay where they are until you do.</p>${csButton("turn-on", "Turn on RichCleaner", sheetOpen ? "" : "big")}</div>`;
    return `<div class="rf-empty cs-empty"><h3>A clear Desktop starts here</h3>${steps()}<p>Then find them here by their name or by what you said.</p></div>`;
  }
  function searchReady() {
    const search = document.getElementById("cleaner-search");
    if (search) search.disabled = !files && !query.trim();
  }
  function paintState() {
    if (!document.getElementById("cleaner-list")) return;
    paintBar(); paintNeed();
    if (!entries.length && !query.trim()) { const list = document.getElementById("cleaner-list"); fill(list, emptyState()); list.closest(".rf-win-body").classList.add("is-alone"); }
    searchReady();
    paintSheet();
  }
  let stateReading = null, stateAgain = false;
  async function readState() {
    if (stateReading) { stateAgain = true; return stateReading; }
    stateReading = (async () => {
      const [view, scribeView] = await Promise.all([call("cleaner_status"), call("dictation_status").catch(() => null)]);
      status = view; scribe = scribeView;
    })();
    try { await stateReading; paintState(); } catch (e) { tell(e); } finally { stateReading = null; }
    if (stateAgain) { stateAgain = false; return readState(); }
  }
  // The narrow window's two panes (rule 11): a row opens its details over the list.
  const narrow = () => window.matchMedia("(max-width: 759px)").matches;
  function showDetails(on) {
    detailsShown = !!on;
    root.querySelector(".rf-win")?.classList.toggle("cs-show-det", detailsShown);
  }
  // macOS's answers are noticed without another press (rule 5): while a question is out, the window
  // reads again once a second; coming back to the window with it still unanswered means no.
  let watching = null;
  function watch() {
    if (watching) return;
    watching = setInterval(async () => {
      if (!micWait && !axWait) { clearInterval(watching); watching = null; return; }
      await readState();
      if (!scribe) return;
      let changed = false;
      if (axWait && scribe.ax === "allowed") { axWait = null; changed = true; }
      if (micWait && scribe.mic === "allowed") { micWait = null; changed = true; }
      if (micWait && micWait.asking && scribe.mic !== "asking") { micWait = null; changed = true; }
      if (changed) { await call("dictation_permissions_changed", {forward:false}).catch(() => {}); paintState(); }
    }, 1000);
  }
  if (!panel) {
    window.addEventListener("blur", () => { if (axWait) axWait.blurred = true; if (micWait && micWait.settings) micWait.blurred = true; });
    window.addEventListener("focus", () => {
      if (!(axWait && axWait.blurred) && !(micWait && micWait.blurred)) return;
      setTimeout(async () => {
        await readState();
        if (axWait && axWait.blurred && scribe && scribe.ax !== "allowed") axWait = null;
        if (micWait && micWait.blurred && scribe && scribe.mic !== "allowed") micWait = null;
        paintState();
      }, 1500);
    });
  }
  // A press that went wrong is said in the sheet when it is open, else as the quiet row.
  function said(error) {
    if (sheetOpen) { told = String(error); paintSheet(); } else tell(error);
  }
  // The window's own presses. Returns true when it took the press.
  async function windowAction(action, b, keyboard) {
    switch (action) {
      case "state": case "setup": openSheet(); return true;
      case "close-sheet": case "veil": closeSheet(keyboard); return true;
      case "back": showDetails(false); if (keyboard) root.querySelector(`[data-select="${CSS.escape(selected || "")}"]`)?.focus(); return true;
      case "keys": keysOpen = !keysOpen; paintSheet(); return true;
    }
    const run = {
      // Turns RichCleaner on; from setup the sheet then closes on the window that shows how to use it.
      "turn-on": async () => {
        // RichCleaner hears through RichScribe: Turn on turns RichScribe on first when it is off.
        if (!scribeOn()) { const v = await call("dictation_set_on", {on:true}); if (v) scribe = v; }
        status = await call("cleaner_set_enabled", {enabled:true});
        const closing = sheetOpen && sheetMode === "setup";
        if (closing) { sheetOpen = false; told = null; refused = null; }
        await readState();
        if (closing && keyboard) document.getElementById("cleaner-state")?.focus({preventScroll: true});
      },
      toggle: async () => {
        if (!status.enabled && !scribeOn()) { const v = await call("dictation_set_on", {on:true}); if (v) scribe = v; }
        status = await call("cleaner_set_enabled", {enabled:!status.enabled}); await readState();
      },
      inbox: async () => { status = await call("cleaner_set_inbox_first", {on:!status.inboxFirst}); paintState(); },
      key: async () => {
        const v = await call("dictation_set_key", {key:Number(b.dataset.k)});
        if (v) { scribe = v; status.key = v.key; const hint = document.getElementById("cleaner-note")?.nextElementSibling; if (hint) hint.textContent = `Type or click in the box and tap F${v.key} to say it.`; }
        keysOpen = false; paintState();
      },
      // RichScribe turns on in place, with the call its own switch makes (rule 5).
      "scribe-on": async () => { const v = await call("dictation_set_on", {on:true}); if (v) scribe = v; await readState(); },
      "allow-mic": async () => {
        if (micWait) return;
        if (!scribe || scribe.mic === "unknown" || scribe.mic === "asking") {
          micWait = {asking:true}; paintState();
          const v = await call("dictation_ask_microphone"); if (v) scribe = v;
        } else {
          // Asked before and refused: only System Settings can allow it now.
          micWait = {settings:true, blurred:false}; paintState();
          await call("dictation_open_settings", {pane:"microphone"});
        }
        paintState(); watch();
      },
      "allow-ax": async () => {
        if (axWait) return;
        axWait = {blurred:false}; paintState();
        const prompted = await call("dictation_ask_accessibility").catch(() => false);
        if (prompted !== true) await call("dictation_open_settings", {pane:"accessibility"});
        watch();
      },
      folder: async () => { const v = await call("cleaner_choose_root"); refused = v.refused || null; status = v; if (refused && !sheetOpen) { openSheet("folder"); return; } paintState(); if (refused) paintSheet("folder"); },
    }[action];
    if (!run) return false;
    if (b.dataset.busy) return true;
    b.dataset.busy = "1"; told = null;
    try { await run(); }
    catch (e) {
      if (action === "allow-mic") micWait = null;
      if (action === "allow-ax") axWait = null;
      paintState(); said(e);
    } finally { delete b.dataset.busy; }
    return true;
  }
  // Escape closes from the top (rule 14): the key chooser, then the Settings menu (its own Escape),
  // then the sheet, then a narrow window's details; only then the window, as on main (below).
  if (!panel) window.addEventListener("keydown", event => {
    if (event.key !== "Escape" || event.isComposing) return;
    if ([...document.querySelectorAll('.settings [role="dialog"]')].some(n => n.getClientRects().length)) return;
    const took = () => { event.preventDefault(); event.stopImmediatePropagation(); };
    if (keysOpen) { took(); keysOpen = false; paintSheet(); root.querySelector('.cs-sheet [data-action="keys"]')?.focus(); return; }
    if (sheetOpen) { took(); closeSheet(true); return; }
    if (detailsShown && narrow()) { took(); showDetails(false); root.querySelector(`[data-select="${CSS.escape(selected || "")}"]`)?.focus(); }
  }, true);
  // Tab stays in the open sheet.
  root.addEventListener("keydown", event => {
    if (event.key !== "Tab" || !sheetOpen) return;
    const sheet = root.querySelector(".cs-sheet");
    const controls = sheet ? [...sheet.querySelectorAll("button, input, textarea")].filter(n => !n.disabled && n.getClientRects().length) : [];
    if (!controls.length) return;
    if (!sheet.contains(document.activeElement)) { event.preventDefault(); controls[0].focus(); return; }
    if (event.shiftKey && document.activeElement === controls[0]) { event.preventDefault(); controls[controls.length - 1].focus(); }
    else if (!event.shiftKey && document.activeElement === controls[controls.length - 1]) { event.preventDefault(); controls[0].focus(); }
  });
  function paintLibrary() {
    root.innerHTML=`<section class="rf-win"><header class="rf-win-bar"><div class="cs-bar-left"><div class="app-title app-title--bar"><img class="app-title-icon" src="assets/app-icons/richcleaner-128.png" alt=""><span class="app-title-name">RichCleaner</span></div><button type="button" class="cs-state" id="cleaner-state" data-action="state" hidden></button></div><label class="rf-search"><input id="cleaner-search" type="search" placeholder="Search filed Desktop files" aria-label="Search filed Desktop files"></label></header><div class="rf-win-body"><div class="rf-list" id="cleaner-list" role="listbox" aria-label="RichCleaner files"></div><aside class="rf-det" id="cleaner-details" aria-label="Selected file"></aside></div><div id="cleaner-sheet"></div></section>`;
    let timer;document.getElementById("cleaner-search").addEventListener("input",event=>{query=event.target.value;showDetails(false);generation++;clearTimeout(timer);timer=setTimeout(()=>load(false),100);});
    document.getElementById("cleaner-list").addEventListener("scroll",event=>{const list=event.target;if(next!==null && list.scrollTop+list.clientHeight>=list.scrollHeight-100)load(true);});load(false);
  }
  const dismiss = () => call("cleaner_panel_dismiss", {shown: shownId}).catch(tell);
  // Several files after Move them now: the panel re-reads them and says what happened to each.
  async function moveBatchNow(id) {
    const capture = operation;
    paintPanel({...capture, stage:"filing", folder:capture.moveFolder || capture.folder});
    try { await call("cleaner_action",{id,action:"move-batch-now",note:null}); }
    finally { if (operation.id === capture.id) { operation = capture; await refreshScheduledCapture(true); } }
  }
  root.addEventListener("click",async event=>{
    const row=event.target.closest("[data-select]");if(row){const arrow=fromArrow;fromArrow=false;try{await flushEdits();}catch(e){tell(e);return;}selected=row.dataset.select;for(const node of root.querySelectorAll("[data-select]"))node.setAttribute("aria-selected",String(node===row));paintDetails();if(!arrow){showDetails(true);if(narrow())root.querySelector(".cs-back")?.focus();}return;}
    const b=event.target.closest("[data-action]");if(!b || b.getAttribute("aria-disabled")==="true")return;const action=b.dataset.action,id=b.dataset.id;
    if(!panel && await windowAction(action,b,event.detail===0))return;
    if(action==="dismiss"){dismiss();return;}
    if(action==="notice-ok"){document.getElementById("cleaner-notice")?.remove();root.querySelector(".rf-win")?.classList.remove("has-notice");return;}
    if(action==="sound"){call("cleaner_open_sound").catch(tell);return;}
    if(action==="allow-mic"){call("cleaner_open_main",{surface:"scribe"}).catch(tell);return;}
    if(action==="open"){
      if(opening.has(id))return;
      opening.add(id);
    }
    try{
      if(panel && (["finish","cancel"].includes(action) || action.startsWith("move-time:"))){await call("cleaner_capture_control",{id,action});return;}
      if(action==="settings"){await call("cleaner_open_window",{sheet:true});return;}
      if(action==="library"){await call("cleaner_open_window");return;}
      if(action==="edit-focus"){if(panel)await call("cleaner_open_window",{id});else await openNote(id);return;}
      if(action==="show-place"){await call("cleaner_action",{id,action,note:null});return;}
      if(panel && action==="move-batch-now"){await moveBatchNow(id);return;}
      if(!panel)await flushEdits();
      const capture = operation;
      const choice = action.startsWith("set-time:") ? action.slice(9) : null;
      b.disabled=true;
      // Round 140.1: Move it now shows the app's own Filing to … for as long as the move takes.
      if(panel && (action==="move-it-now" || choice==="now") && capture.entry?.scheduled) paintPanel({...capture, stage:"filing", folder:folderOf(capture.entry.scheduled) || capture.moveFolder});
      const result=await call("cleaner_action",{id,action:action==="move-it-now" ? "move-time:now" : choice ? "move-time:"+choice : action,note:null});
      // A file without a time first has its folder chosen: the owner shows that operation itself.
      if(panel && (operation.id !== capture.id || result?.started)) return;
      if(panel && (action==="move-it-now" || choice)){
        paintPanel({...capture, entry:result, stage:stageOf(result), already:!!choice && !!result.scheduled && !result.notMoved});
        return;
      }
      if(panel && action==="locate"){
        if(!result.id)return;
        if(capture.batch){operation=capture;await refreshScheduledCapture(true);}
        else paintPanel({...capture, entry:result, stage:stageOf(result), already:false});
        return;
      }
      // Open and Show in Folder change nothing on the panel unless the file was found somewhere else.
      if(panel && ["open","reveal"].includes(action) && result.path===capture.entry?.path) return;
      if(panel && result.id) paintPanel({...capture,stage:action==="undo" ? "draft" : ["open","reveal"].includes(action) ? stageOf(result) : capture.stage,entry:result,noteSaved:true,already:false,message:action==="undo" ? "Filing undone. Your note is kept." : ""});
      if(!panel) await load(false);
    }catch(e){
      if(panel && operation.stage==="filing") paintPanel({...operation, stage:operation.entry ? stageOf(operation.entry) : "error"});
      tell(e);
    }finally{
      b.disabled=false;
      if(action==="open"){
        opening.delete(id);
        downloading.delete(id);
        for(const control of root.querySelectorAll('[data-action="open"]')){
          if(control.dataset.id===id){control.classList.remove("is-busy");control.removeAttribute("aria-disabled");control.textContent="Open";}
        }
      }
    }
  });
  root.addEventListener("keydown",event=>{if(event.key==="Escape" && panel && ["checking","listening","writing","choosing"].includes(operation.stage)){event.preventDefault();call("cleaner_capture_control",{id:operation.id,action:"cancel"}).catch(tell);}else if(event.key==="Escape" && panel && operation.stage && operation.stage!=="idle" && closable(operation.stage)){event.preventDefault();dismiss();}const row=event.target.closest("[data-select]");if(row && ["ArrowDown","ArrowUp"].includes(event.key)){event.preventDefault();const rows=[...root.querySelectorAll("[data-select]")];const nextRow=rows[rows.indexOf(row)+(event.key==="ArrowDown" ? 1 : -1)];if(nextRow){fromArrow=true;nextRow.click();nextRow.focus();}}});
  // Save after editing stops or focus leaves. The owner commits locally before updating metadata.
  let saveTimer,saveChain=Promise.resolve(),saveBusy=0,deferredRefresh=false;
  function dirty(){const field=document.getElementById("cleaner-note");return field && entries.find(e=>e.id===field.dataset.id)?.note!==field.value;}
  function saveNote(field){
    const value=field.value,fileId=field.dataset.id;saveBusy++;
    const task=saveChain.then(async()=>{
      if(entries.find(e=>e.id===fileId)?.note===value)return;
      const hint=()=>selected===fileId ? document.getElementById("cleaner-save-state") : null;
      if(hint())hint().textContent="Saving…";
      try{const result=await call("cleaner_action",{id:fileId,action:"edit",note:value});const index=entries.findIndex(e=>e.id===fileId);if(index>=0)entries[index]=result;
        const current=document.getElementById("cleaner-note");if(hint())hint().textContent=current?.value===value ? "Saved" : "Unsaved changes";
      }catch(e){if(hint())hint().textContent="Couldn't save. Your changes are still here";throw e;}
    }).finally(()=>{saveBusy--;if(!saveBusy && deferredRefresh && !dirty() && !document.getElementById("cleaner-note")?.matches(":focus")){deferredRefresh=false;load(false);}});
    saveChain=task.catch(()=>{});return task;
  }
  function flushEdits(){clearTimeout(saveTimer);const field=document.getElementById("cleaner-note");return field ? saveNote(field) : saveChain;}
  root.addEventListener("input",event=>{if(event.target.id!=="cleaner-note")return;clearTimeout(saveTimer);const field=event.target;const hint=document.getElementById("cleaner-save-state");if(hint)hint.textContent="Unsaved changes";saveTimer=setTimeout(()=>saveNote(field).catch(tell),600);});
  root.addEventListener("focusout",event=>{if(event.target.id!=="cleaner-note")return;clearTimeout(saveTimer);if(dirty())saveNote(event.target).catch(tell);else if(deferredRefresh && !saveBusy){deferredRefresh=false;load(false);}});
  if(!panel && native.window?.getCurrentWindow){const win=native.window.getCurrentWindow();let closing=false;win.onCloseRequested(async event=>{if(closing || !dirty() && !saveBusy)return;event.preventDefault();try{await flushEdits();closing=true;await win.close();}catch(e){tell(e);}}).catch(tell);
    // Escape closes the window as its red button does (same save-first path), unless a popup in it is open: that Escape is the popup's.
    // (The sheet, its key chooser and a narrow window's details take theirs first: round 145 rule 14, above.)
    window.addEventListener("keydown",event=>{if(event.key!=="Escape" || event.isComposing || [...document.querySelectorAll('[role="dialog"]')].some(n=>n.getClientRects().length))return;event.preventDefault();win.close().catch(tell);},true);}
  // Back in the window (after Turn on RichCleaner in the main window, say), read the switch and the list
  // again, so an off state that is no longer true never stays on screen (round 58); never while the note is being edited.
  if(!panel){const back=()=>{if(document.hidden || !document.getElementById("cleaner-list") || saveBusy || dirty() || document.activeElement?.id==="cleaner-note")return;load(false);};window.addEventListener("focus",back);document.addEventListener("visibilitychange",back);}
  document.body.className=panel ? "cleaner-panel" : "cleaner-library";
  document.documentElement.classList.toggle("cleaner-panel",panel);
  native.event.listen("rich://cleaner", ({payload: view}) => {
    if (panel) {
      if (view.stage === "library-changed") refreshScheduledCapture().catch(tell);
      else paintPanel(view);
    } else if (!saveBusy && !dirty() && !document.getElementById("cleaner-note")?.matches(":focus")) {
      load(false);
    } else {
      deferredRefresh = true;
    }
  }).catch(tell);
  // macOS is still fetching the contents of a file being opened: Open turns into Opening… in place.
  native.event.listen("rich://cleaner-download",event=>{
    const {id}=event.payload;
    if(!opening.has(id))return;
    downloading.add(id);
    for(const control of root.querySelectorAll('[data-action="open"]')){
      if(control.dataset.id===id){control.classList.add("is-busy");control.setAttribute("aria-disabled","true");control.innerHTML=G.spin+"Opening…";}
    }
  }).catch(tell);
  if (!panel) native.event.listen("rich://cleaner-edit", ({payload})=>openNote(payload).catch(tell)).catch(tell);
  if (!panel) {
    // Round 145: Settings in RichOS and the capture panel open the sheet in this window; RichCleaner,
    // RichScribe and RichScribe's voice download changing anywhere are read again here.
    native.event.listen("rich://cleaner-sheet", () => openSheet()).catch(tell);
    for (const name of ["rich://cleaner-status", "rich://dictation", "rich://voice-model"]) native.event.listen(name, () => { if (document.getElementById("cleaner-list")) readState(); }).catch(tell);
  }
  if (panel) {
    native.event.listen("cleaner-leave", () => root.querySelector(".rf-panel")?.classList.add("kd-leaving")).catch(tell);
    native.event.listen("cleaner-move-time", ({payload}) => {
      if (operation.id !== payload.id || operation.stage !== "listening") return;
      operation.moveTime = payload.choice;
      operation.moveAt = payload.dueAt;
      root.querySelector(".rf-sub").textContent = listeningLine(operation);
      for (const control of root.querySelectorAll(".kd-seg button")) {
        const picked = control.dataset.action === "move-time:" + payload.choice;
        control.classList.toggle("is-gold", picked);
        control.setAttribute("aria-pressed", String(picked));
      }
    }).catch(tell);
    // Round 140.1 rule 5: a paused preview says the recording goes on.
    native.event.listen("cleaner-preview", ({payload}) => {
      if (operation.id !== payload.id || operation.stage !== "listening") return;
      const line = root.querySelector(".dhx-top");
      const tag = line.firstElementChild;
      tag.className = payload.preview.paused ? "dhx-paused" : "dhx-tag";
      if (payload.preview.paused) tag.innerHTML = G.pause + "Preview paused";
      else tag.textContent = "Preview";
      line.lastElementChild.textContent = payload.preview.paused ? "Still listening. Every word you say is kept." : payload.preview.text || "";
      line.style.minHeight = Math.max(line.getBoundingClientRect().height, parseFloat(line.style.minHeight) || 0) + "px";
    }).catch(tell);
  }
  native.event.listen("cleaner-level",event=>{const level=Math.max(0,Math.min(1,event.payload/100));const pill=root.querySelector(".rf-panel");if(pill)pill.style.setProperty("--lvl",level);root.querySelectorAll(".dh-meter i").forEach((bar,i)=>bar.style.transform=`scaleY(${Math.max(.08,level*[.5,.8,1,.8,.5][i])})`);}).catch(tell);
  if(panel){let last="";new ResizeObserver(()=>{const pill=root.querySelector(".rf-panel");if(!pill)return;const w=728,h=Math.ceil(pill.getBoundingClientRect().height+48),key=`${w}:${h}`;if(key!==last){last=key;call("cleaner_panel_size",{w,h}).catch(tell);}}).observe(root);}
  call("cleaner_status").then(view=>{status=view;if(!panel && window.RichSettings){window.RichSettings.registerCleaner({open:()=>openSheet(),paint:()=>paintBar()});window.RichSettings.registerBugReport({open:kind=>call("cleaner_open_main",{surface:kind==="idea" ? "idea" : "bug"}).catch(tell)});window.RichSettings.registerDurable({saveTheme:theme=>call("set_theme",{theme}),saveScale:scale=>call("set_font_scale",{scale})});}if(window.RichTheme)window.RichTheme.sync({theme:view.theme,font_scale:view.fontScale});if(panel)paintPanel(view.operation);else paintLibrary();}).catch(tell);
})();
