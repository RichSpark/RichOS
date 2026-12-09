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
  const opening = new Set(), downloading = new Set();
  const button = (action, text, id, cls) => `<button type="button" class="${cls || "rf-quiet"}" data-action="${action}"${id ? ` data-id="${esc(id)}"` : ""}>${esc(text)}</button>`;
  const openButton = id => button("open", downloading.has(id) ? "Downloading from iCloud…" : "Open", id, "rf-open");
  function icon(entry) { const ext = name(entry).split(".").pop().toUpperCase().slice(0,5); return `<svg class="fico" viewBox="0 0 40 48" width="44" height="52" aria-hidden="true"><path d="M6 1h19l10 10v36H6z" fill="var(--surface)" stroke="var(--line-control)"/><path d="M25 1v10h10" fill="var(--gold)"/><text x="20" y="38" text-anchor="middle" font-family="var(--font)" font-size="9" fill="var(--ink)">${esc(ext)}</text></svg>`; }
  function tell(error) {let target=document.getElementById("cleaner-error");if(!target){target=document.createElement("p");target.id="cleaner-error";target.className="rf-error";target.setAttribute("role","alert");root.prepend(target);}target.textContent=String(error);}
  function noteMode(e) {return e.projection.mode==="embedded" ? "Note inside the file: current" : e.projection.mode==="older" ? "Note saved in RichOS. The note inside the file is older" : `Note saved in RichOS only. ${e.projection.reason || ""}`;}
  function actions(e) {return openButton(e.id)+button("reveal","Show in Folder",e.id)+(e.undo ? button("undo","Undo filing",e.id) : "")+button("edit-focus","Edit note",e.id);}
  const captureProblems = new Map([
    ["no-sound", "I can't hear anything. Check that your microphone is on."],
    ["did-not-catch", "I didn't catch anything. Say the note again."],
    ["no-microphone", "I need the microphone to hear you."],
    ["model-missing", "I'm still downloading the voice AI. Try again in a few minutes."],
    ["no-text-box", "RichCleaner couldn't write down the note. Try again."],
    ["could-not-write", "RichCleaner couldn't write down the note. Try again."],
    ["no-accessibility", "Allow RichScribe in Accessibility settings, then try again."],
    ["voice-still-listening", "Voice mode is still listening. Try again when it stops."],
  ]);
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
  function moveButtons(choice, id) {
    return `<div class="kd-seg" role="group" aria-label="When it moves out of sight">${moveChoices.map(([value, label]) =>
      `<button type="button" class="${value === choice ? "is-gold" : ""}" aria-pressed="${value === choice}" data-action="move-time:${value}" data-id="${esc(id)}">${label}</button>`
    ).join("")}</div>`;
  }
  function listeningLine(view) {
    const next = view.moveTime === "never" ? "It stays on your Desktop."
      : view.moveAt ? `It stays on your Desktop until ${when(view.moveAt)}.`
      : "It moves out of sight right away.";
    return `Tap F${view.key || status.key || 1} to finish. ${next}`;
  }
  function moveChip(scheduled) {
    if (scheduled.retryAt) return "Waiting to move";
    if (scheduled.failed) return "Move needs attention";
    return scheduled.dueAt ? `Moves ${when(scheduled.dueAt)}` : "Stays on your Desktop";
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
  function paintPanel(view) {
    operation=view;
    if(view.quiet)return;
    if (view.stage==="idle") { root.innerHTML="";return; }
    const e=view.entry, f=e || view.file;
    const listening = view.stage === "listening";
    const batch = view.batch;
    const selection = batch?.names;
    const texts={busy:"Still sorting the previous file",checking:"Checking the file…",listening:"Listening",writing:"Writing it down…",saved:"Note saved",choosing:"Choosing a folder…",filing:`Filing to ${view.folder || "your folder"}…`,filed:`Filed to ${e ? e.folder : "your folder"}`,"inbox-pending":"Safely stored in Inbox",inbox:"Stored in Inbox",draft:"Note saved, not filed",canceled:"Canceled",error:"Couldn't complete it"};
    if(batch){
      texts.busy="Still sorting the previous selection";
      texts.checking=`Checking ${batch.total} files…`;
      texts["inbox-pending"]=`${view.batchStored} of ${batch.total} files in Inbox`;
      if(view.batchResult)texts["batch-result"]=batchSummary(view.batchResult,view.folder);
    }
    const batchWaiting = view.batchResult?.scheduled;
    const sameBatchTime = batchWaiting > 0 && batchWaiting === batch?.total && (view.moveAt || view.moveTime === "never");
    const schedule = e?.scheduled || (sameBatchTime ? {dueAt:view.moveAt} : null);
    if (schedule) texts[view.stage] = schedule.dueAt
      ? `Note saved. On your Desktop until ${when(schedule.dueAt)}`
      : "Note saved. It stays on your Desktop";
    let controls="";
    if(view.stage==="listening") controls=button("finish","Done",view.id,"dov-btn")+button("cancel","Cancel",view.id);
    else if(["checking","writing","choosing"].includes(view.stage)) controls=button("cancel","Cancel",view.id);
    else if(e && ["filed","inbox","inbox-pending","draft","error","busy"].includes(view.stage)) controls=actions(e)+button("library","Recent files");
    if(view.stage==="error" && (!e || view.needsFilingFolder)) controls=button("settings","RichCleaner settings")+button("library","Recent files");
    if(batch && ["inbox-pending","busy","batch-result"].includes(view.stage))controls=button("library","Recent files");
    if (schedule || batchWaiting) {
      controls = e ? openButton(e.id) + button("move-it-now","Move it now",e.id)
        + button("edit-focus","Edit note",e.id) : button("move-batch-now","Move it now",view.id);
      controls += button("library","Recent files");
    }
    let sub = view.message || "";
    if (view.stage === "error") sub = captureProblems.get(sub) || sub;
    if(listening) sub=listeningLine(view);
    if(schedule?.retryAt) sub=e.problem || "RichCleaner is waiting to move this file.";
    else if(schedule?.dueAt) sub=`Then RichCleaner moves it to ${schedule.destination?.Inbox ? "Inbox" : schedule.destination?.Category?.folder || view.moveFolder || "your folder"}.`;
    if(view.stage==="choosing") sub=batch ? "Cancel keeps the note and leaves the files where they are." : "Cancel keeps the note and leaves the file where it is.";
    if(view.batchResult?.localNote) {
      const count = view.batchResult.localNote;
      sub = `The note is saved in RichOS only for ${count} ${count === 1 ? "file" : "files"}. See Recent files for details.`;
    }
    root.innerHTML=`<section class="rf-panel ${view.stage==="listening" ? "is-listen" : ""}" aria-label="RichCleaner capture">
      ${f || selection ? `<div class="rf-file"><span class="rf-thumb">${icon(f || {path:"FILES"})}</span><div class="rf-ident"><div class="rf-name">${esc(batch ? `${batch.total} Desktop files` : f.name || name(f))}</div><div class="rf-where" title="${esc(selection ? selection.join(", ") : f.path)}">${esc(selection ? selectedNames(selection) : f.path)}</div></div><span class="rf-mark"><img src="assets/app-icons/richcleaner-128.png" alt=""></span></div>` : ""}
      ${listening ? '<div class="dhx-top" aria-live="off"><span class="dhx-tag">Preview</span><span class="dhx-words"></span></div>' : ""}
      <div class="rf-stage"><span class="dh-orb" aria-hidden="true">${view.stage==="listening" ? "●" : ["filed","saved","inbox-pending","inbox","scheduled"].includes(view.stage) ? "✓" : ""}</span>
      <strong class="dh-label" role="status">${esc(texts[view.stage] || view.stage)}</strong>${view.stage==="listening" ? '<span class="dh-meter" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>' : ""}
      ${sub ? `<p class="rf-sub">${esc(sub)}</p>` : ""}<div class="rf-acts is-row">${controls}</div></div>
      ${view.noteSaved && (e || view.batchNote) ? `<div class="rf-note"><span class="rf-note-k">${view.cleaned ? "Your note, cleaned up" : "Your note"}</span>${esc(e?.note || view.batchNote)}</div>` : ""}
      ${["filed","inbox","inbox-pending"].includes(view.stage) && e ? `<p class="rf-sub">${esc(noteMode(e))}</p>` : ""}
      ${["checking","writing","choosing","filing"].includes(view.stage) ? '<div class="rf-bar" aria-hidden="true"></div>' : ""}
      ${listening ? `<div class="kd">${moveButtons(view.moveTime || "now", view.id)}<kbd class="dov-kcap">space</kbd></div>` : ""}
      </section>`;
  }
  function refreshBatchResult(shown, entries) {
    const batchResult = {filed:0, inbox:0, draft:0, skipped:Math.max(0, shown.batch.total - entries.length),
      failed:0, localNote:0, scheduled:0};
    const times = new Set();
    let deferred = false, downloading = false;
    for (const entry of entries) {
      if (entry.scheduled) {
        batchResult.scheduled++;
        times.add(entry.scheduled.dueAt ?? null);
        if (entry.scheduled.failed || entry.scheduled.retryAt) deferred = true;
        if (entry.problem?.includes("downloading from iCloud")) downloading = true;
      } else if (entry.phase === "filed") {
        batchResult[entry.inbox ? "inbox" : "filed"]++;
        if (entry.projection.mode !== "embedded") batchResult.localNote++;
      } else {
        batchResult[entry.problem ? "failed" : "draft"]++;
      }
    }
    const sameTime = !deferred && times.size === 1;
    const moveAt = sameTime ? times.values().next().value : null;
    paintPanel({...shown, batchResult, moveAt, folder:shown.moveFolder,
      moveTime:sameTime && moveAt === null ? "never" : null,
      message:downloading ? "RichCleaner is waiting for the iCloud download." : null});
  }

  let panelRefresh = 0;
  async function refreshScheduledCapture() {
    const shown = operation;
    const batch = shown.batchResult?.scheduled > 0;
    if (!batch && !shown.entry?.scheduled) return;
    const revision = ++panelRefresh;
    const detail = await call("cleaner_details", batch ? {id:shown.id,batch:true} : {id:shown.entry.id});
    if (revision !== panelRefresh || shown !== operation) return;
    if (batch) {
      refreshBatchResult(shown, detail.entries);
      return;
    }
    const {entry} = detail;
    if (!entry) return;
    let stage = "scheduled";
    if (!entry.scheduled) stage = entry.phase === "filed" ? (entry.inbox ? "inbox" : "filed") : "draft";
    paintPanel({...shown, stage, entry, message: entry.problem});
  }
  function paintList(total, detail) {
    const list=document.getElementById("cleaner-list");
    const pending = query.trim() ? [] : waiting;
    const recent = query.trim() ? entries : entries.filter(entry => !entry.scheduled);
    const heading = (label, count, second = false) => `<div class="rf-list-head${second ? " kd-second" : ""}"><b>${label}</b><span>${count} ${count===1 ? "file" : "files"}</span></div>`;
    const row = e => {
      const fileName = name(e);
      return `<button type="button" role="option" aria-selected="${selected===e.id}" class="rf-row" data-select="${esc(e.id)}"><span class="rf-ico">${icon(e)}</span><span class="rf-row-text"><span class="rf-nm" title="${esc(fileName)}"><span class="h">${esc(fileName.slice(0,-15))}</span><span class="t">${esc(fileName.slice(-15))}</span></span><span class="rf-row-note">${esc(e.note)}</span><span class="rf-row-meta">${e.scheduled ? `<span class="rf-chip">${esc(moveChip(e.scheduled))}</span>` : `${esc(e.folder || "Not filed")} · ${esc(new Date(e.updated).toLocaleString())}${e.pendingSort ? '<span class="rf-chip">In Inbox · sorting</span>' : e.phase==="draft" ? '<span class="rf-chip">Not filed</span>' : e.inbox ? '<span class="rf-chip">Inbox</span>' : ""}`}</span></span></button>`;
    };
    list.innerHTML = (pending.length ? heading("Still on your Desktop", pending.length) + pending.map(row).join("") : "")
      + heading(query.trim() ? "Search results" : "Recent files", Math.max(0,total-pending.length), pending.length > 0)
      + recent.map(row).join("");
    // Off, the empty window says so and offers the switch.
    if(!entries.length && !query && status.enabled===false) {list.innerHTML+=`<div class="rf-empty"><img src="assets/app-icons/richcleaner-128.png" alt=""><h3>RichCleaner is off</h3><p>Turn it on to file the Desktop files you describe. Your files stay where they are until you do.</p>${button("settings","Turn on RichCleaner",null,"rf-open")}</div>`;selected=null;paintDetails();return;}
    if(!entries.length) {list.innerHTML+=`<div class="rf-empty"><img src="assets/app-icons/richcleaner-128.png" alt=""><h3>${query ? "No matching files" : "A clear Desktop starts here"}</h3><p>${query ? "Try a different filename or words from your note." : `Select the Desktop files, tap F${status.key || 1}, describe your selection and tap the same key again.`}</p></div>`;selected=null;paintDetails();return;}
    if(!selected || !entries.some(e=>e.id===selected)) selected=(pending[0] || entries[0]).id;
    for(const row of list.querySelectorAll("[data-select]")) row.setAttribute("aria-selected",String(row.dataset.select===selected));paintDetails(detail);
  }
  function paintDetails(verified) {
    const detail=document.getElementById("cleaner-details");const e=entries.find(e=>e.id===selected);
    detail.hidden=!e;if(!e)return;
    detail.innerHTML=`<div class="rf-det-top"><span class="rf-det-thumb">${icon(e)}</span><div><h2 class="rf-det-name">${esc(name(e))}</h2><div class="rf-det-kind">${esc(e.identity.size.toLocaleString())} bytes</div></div></div>
      <div class="rf-det-acts">${verified?.available ? openButton(e.id)+button("reveal","Show in Folder",e.id) : button("locate","Locate original",e.id)}</div>
      ${e.scheduled ? `<section class="rf-sec"><p class="kd-when">${esc(moveChip(e.scheduled))}</p>${moveButtons(e.scheduled.choice, e.id)}</section>` : ""}
      <section class="rf-sec"><h3 class="rf-sec-t">Where it is</h3><p class="rf-path">${esc(e.path)}</p><p>${esc(noteMode(e))}</p>${e.problem ? `<p class="rf-error">${esc(e.problem)}</p>` : ""}</section>
      <section class="rf-sec"><div class="rf-sec-h"><label class="rf-sec-t" for="cleaner-note">Your note</label><span class="rf-sec-s" id="cleaner-save-state" role="status">Saved</span></div><textarea id="cleaner-note" class="rf-edit" data-id="${esc(e.id)}">${esc(e.note)}</textarea><p>Type or click in the box and tap F${status.key || 1} to say it.</p></section>
      <section class="rf-sec"><h3 class="rf-sec-t">Filing</h3><p>Changing the note does not move the file. File again asks RichCleaner to choose a folder using this note.</p><div class="rf-det-acts">${button("file-again","File again",e.id)}${e.undo ? button("undo","Undo filing",e.id) : ""}</div></section>
      ${button("remove","Remove from RichCleaner",e.id,"rf-remove")}<p class="rf-remove-why">The file stays exactly where it is.</p>`;
    if(!verified){const version=++detailGeneration;call("cleaner_details",{id:e.id}).then(answer=>{if(version!==detailGeneration || selected!==e.id)return;const index=entries.findIndex(item=>item.id===e.id);if(index>=0)entries[index]=answer.entry;const field=document.getElementById("cleaner-note");if(field?.matches(":focus") || field?.value!==e.note)return;paintDetails(answer);}).catch(tell);}

  }
  async function load(more) {
    if(loading){if(!more)reload=true;return;}
    loading=true;
    const id=generation, target=more ? null : editTarget;
    try {
      const [answer,view,detail]=await Promise.all([
        call("cleaner_list",{query,offset:more ? next || 0 : 0}),
        more ? null : call("cleaner_status").catch(()=>null),
        target ? call("cleaner_details",{id:target}) : null,
      ]);
      if(view)status=view;
      if(id!==generation)return;
      if(saveBusy || dirty() || !target && document.activeElement?.id==="cleaner-note"){
        deferredRefresh=true;
        return;
      }
      if(!more)waiting=answer.waiting || [];
      const seen=new Set(more ? entries.map(e=>e.id) : waiting.map(e=>e.id));
      entries=(more ? entries : waiting).concat(answer.entries.filter(e=>!seen.has(e.id)));
      next=answer.next;
      if(detail){
        const entry=detail.entry;
        if(entry.id!==target)throw new Error("Couldn't open the requested note");
        const index=entries.findIndex(e=>e.id===target);
        if(index<0)entries.unshift(entry);else entries[index]=entry;
        const waitingIndex=waiting.findIndex(e=>e.id===target);
        if(entry.scheduled){
          if(waitingIndex<0)waiting.unshift(entry);else waiting[waitingIndex]=entry;
        }else if(waitingIndex>=0)waiting.splice(waitingIndex,1);
        selected=target;
        editTarget=null;
      }
      paintList(answer.total,detail);
      if(detail)document.getElementById("cleaner-note")?.focus();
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
  function paintLibrary() {
    root.innerHTML=`<section class="rf-win"><header class="rf-win-bar"><div class="app-title app-title--bar"><img class="app-title-icon" src="assets/app-icons/richcleaner-128.png" alt=""><span class="app-title-name">RichCleaner</span></div><label class="rf-search"><input id="cleaner-search" type="search" placeholder="Search filed Desktop files" aria-label="Search filed Desktop files"></label></header><div class="rf-win-body"><div class="rf-list" id="cleaner-list" role="listbox" aria-label="RichCleaner files"></div><aside class="rf-det" id="cleaner-details" aria-label="Selected file"></aside></div></section>`;
    let timer;document.getElementById("cleaner-search").addEventListener("input",event=>{query=event.target.value;generation++;clearTimeout(timer);timer=setTimeout(()=>load(false),100);});
    document.getElementById("cleaner-list").addEventListener("scroll",event=>{const list=event.target;if(next!==null && list.scrollTop+list.clientHeight>=list.scrollHeight-100)load(true);});load(false);
  }
  root.addEventListener("click",async event=>{
    const row=event.target.closest("[data-select]");if(row){try{await flushEdits();}catch(e){tell(e);return;}selected=row.dataset.select;for(const node of root.querySelectorAll("[data-select]"))node.setAttribute("aria-selected",String(node===row));paintDetails();return;}
    const b=event.target.closest("[data-action]");if(!b)return;const action=b.dataset.action,id=b.dataset.id;
    if(action==="open"){
      if(opening.has(id))return;
      opening.add(id);
    }
    try{
      if(panel && (["finish","cancel"].includes(action) || action.startsWith("move-time:"))){await call("cleaner_capture_control",{id,action});return;}
      if(action==="settings"){await call("cleaner_open_main",{surface:"cleaner"});return;}
      if(action==="library"){await call("cleaner_open_window");return;}
      if(action==="edit-focus"){if(panel)await call("cleaner_open_window",{id});else await openNote(id);return;}
      if(!panel)await flushEdits();
      const capture = operation;
      b.disabled=true;
      const result=await call("cleaner_action",{id,action:action==="move-it-now" ? "move-time:now" : action,note:null});
      if(panel && operation.id !== capture.id) return;
      if(panel && action==="move-it-now"){
        paintPanel({...capture,entry:result,stage:result.scheduled ? "scheduled" : result.inbox ? "inbox" : "filed"});
        return;
      }
      if(panel && action==="move-batch-now"){
        await refreshScheduledCapture();
        return;
      }
      if(panel && result.id) paintPanel({id:operation.id,stage:action==="undo" ? "draft" : operation.stage,entry:result,noteSaved:true,message:action==="undo" ? "Filing undone. Your note is kept." : ""});
      if(!panel) await load(false);
    }catch(e){tell(e);}finally{
      b.disabled=false;
      if(action==="open"){
        opening.delete(id);
        downloading.delete(id);
        for(const control of root.querySelectorAll('[data-action="open"]')){
          if(control.dataset.id===id)control.textContent="Open";
        }
      }
    }
  });
  root.addEventListener("keydown",event=>{if(event.key==="Escape" && panel && ["checking","listening","writing","choosing"].includes(operation.stage)){event.preventDefault();call("cleaner_capture_control",{id:operation.id,action:"cancel"}).catch(tell);}const row=event.target.closest("[data-select]");if(row && ["ArrowDown","ArrowUp"].includes(event.key)){event.preventDefault();const rows=[...root.querySelectorAll("[data-select]")];const nextRow=rows[rows.indexOf(row)+(event.key==="ArrowDown" ? 1 : -1)];if(nextRow){nextRow.click();nextRow.focus();}}});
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
  native.event.listen("rich://cleaner-download",event=>{
    const {id}=event.payload;
    if(!opening.has(id))return;
    downloading.add(id);
    for(const control of root.querySelectorAll('[data-action="open"]')){
      if(control.dataset.id===id)control.textContent="Downloading from iCloud…";
    }
  }).catch(tell);
  if (!panel) native.event.listen("rich://cleaner-edit", ({payload})=>openNote(payload).catch(tell)).catch(tell);
  if (panel) {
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
    native.event.listen("cleaner-preview", ({payload}) => {
      if (operation.id !== payload.id || operation.stage !== "listening") return;
      const line = root.querySelector(".dhx-top");
      const tag = line.firstElementChild;
      tag.className = payload.preview.paused ? "dhx-paused" : "dhx-tag";
      tag.textContent = payload.preview.paused ? "Preview paused" : "Preview";
      line.lastElementChild.textContent = payload.preview.text || "";
      line.style.minHeight = Math.max(line.getBoundingClientRect().height, parseFloat(line.style.minHeight) || 0) + "px";
    }).catch(tell);
  }
  native.event.listen("cleaner-level",event=>{const level=Math.max(0,Math.min(1,event.payload/100));const pill=root.querySelector(".rf-panel");if(pill)pill.style.setProperty("--lvl",level);root.querySelectorAll(".dh-meter i").forEach((bar,i)=>bar.style.transform=`scaleY(${Math.max(.08,level*[.5,.8,1,.8,.5][i])})`);}).catch(tell);
  if(panel){let last="";new ResizeObserver(()=>{const pill=root.querySelector(".rf-panel");if(!pill)return;const w=728,h=Math.ceil(pill.getBoundingClientRect().height+48),key=`${w}:${h}`;if(key!==last){last=key;call("cleaner_panel_size",{w,h}).catch(tell);}}).observe(root);}
  call("cleaner_status").then(view=>{status=view;if(!panel && window.RichSettings){window.RichSettings.registerCleaner({open:()=>call("cleaner_open_main",{surface:"cleaner"}),paint:()=>{}});window.RichSettings.registerBugReport({open:kind=>call("cleaner_open_main",{surface:kind==="idea" ? "idea" : "bug"}).catch(tell)});window.RichSettings.registerDurable({saveTheme:theme=>call("set_theme",{theme}),saveScale:scale=>call("set_font_scale",{scale})});}if(window.RichTheme)window.RichTheme.sync({theme:view.theme,font_scale:view.fontScale});if(panel)paintPanel(view.operation);else paintLibrary();}).catch(tell);
})();
