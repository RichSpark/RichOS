// SCREENSHOTS AND FILES ON THE MAC COMPOSER — CEO ruling §86, 2026-09-24.
//
// His daily-driver app has to take what he hands Rich all day in the terminal: a screenshot, a
// PDF, a CEO input file (`richos-hq/docs/plans/2026-09-24-daily-driver-readiness.md` §4 X3). The
// phone already could; the Mac window could not. This file is the window's half: the tray above
// the composer, paste, drop, a file the thread produced (Add to chat from the Output panel,
// `addRecorded`), remove, and the refusal line. Everything about what a file IS —
// type, size, bytes, where it is kept and the words Rich reads — is the phone's attachment desk
// in Rust (`src-tauri/src/phone/attachments.rs`), reached through `src-tauri/src/mac_attachments.rs`.
// Nothing here decides whether a file is acceptable except to save a 25 MB round trip, and that
// check uses the desk's own sentence (`tests/attachments.js` joins the two).
//
// THE DESIGN REFERENCE is round 12.1's attachment append (`design/mockups/rounds/round-12.1/`,
// frozen, read and never edited): a tray grows above the text line, every item has its own
// remove control, a file is a chip with its name, type and size, and "what you type goes in the
// same bubble". The Mac composer's own tokens are used for every color; there is no new one.
//
// THE PLUS (round 50/51) opens macOS's own picker for files and folders (`attach_pick_files` in
// `mac_attachments.rs`); what he picks is shelved in Rust exactly like a drop and takes the
// drop's road from here (`addPicked` → `addDropped`), so the page never names a path either way.
//
// A FOLDER (round 51: "just add files and folders"), dropped or picked, is a chip like a file's
// with the round's folder glyph and "Folder · N items". It is not copied: Send names it to Rich by
// its path (`FolderRef` in `mac_attachments.rs`).
//
// A dropped or picked picture gets its thumbnail from the checked staging copy.
// The tray lasts until quit. The desk sweeps staged files after seven days.
"use strict";

(function () {
  /// The desk's limits, restated ONLY to refuse before a large paste crosses the bridge. The
  /// desk re-checks every one of them.
  const MAX_FILES = 10;
  const MAX_FILE_BYTES = 25 * 1024 * 1024;
  /// VERBATIM from `Origin::Mac` in `phone/attachments.rs` and the count limit beside it;
  /// `tests/attachments.js` asserts they are byte-identical.
  const TOO_LARGE = "This file is larger than 25 MB, the most RichOS takes in one file. Nothing was attached.";
  const TOO_MANY = "A message can carry at most 10 files.";
  const STILL_ADDING = "A file is still being added. Press Send again in a moment.";
  /// Round 51's words for the drop zone (`r51.js` `dragOn`), now that a folder lands too.
  const DROP_HINT = "Drop files or folders here to hand them to Rich";
  /// A folder's kind as `mac_attachments.rs` answers it (`FOLDER_MEDIA_TYPE`).
  const FOLDER_TYPE = "inode/directory";
  /// Round 51's folder glyph (`r51.js` `ICON.folder`), drawn in the chip's tile.
  const FOLDER_ICON =
    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>';
  const GONE = " is no longer waiting to be sent. Attach it again; your words are still in the box.";

  let bridge = null;
  let composerKey = () => null;
  let onChange = () => {};
  let renderedKey = undefined;
  let dirty = true;
  let dragging = false;
  let nextSeq = 0;
  let preview = null;
  const trays = new Map();
  const pendingPicks = new Set();
  let noteLines = [];

  const el = (id) => document.getElementById(id);

  /// 32 hex characters: a valid desk id (`[A-Za-z0-9_-]{1,128}`) without depending on
  /// `crypto.randomUUID`, which a `file://` page (the browser harness) does not have.
  function freshId() {
    const bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);
    return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  }

  function trayFor(key, create) {
    if (!key) return null;
    let tray = trays.get(key);
    if (!tray && create) {
      tray = { key, draftId: freshId(), items: [] };
      trays.set(key, tray);
    }
    return tray || null;
  }

  function changed() {
    dirty = true;
    render();
    onChange();
  }

  /// Sizes in the units his Finder shows, one decimal where it helps.
  function formatSize(bytes) {
    if (bytes < 1024) return bytes + " bytes";
    if (bytes < 1024 * 1024) return Math.round(bytes / 1024) + " KB";
    const mb = bytes / (1024 * 1024);
    return (mb < 10 ? mb.toFixed(1) : Math.round(mb)) + " MB";
  }

  function extensionOf(name) {
    const dot = name.lastIndexOf(".");
    return dot > 0 ? name.slice(dot + 1, dot + 5).toUpperCase() : "FILE";
  }

  function note(line) {
    noteLines.push(line);
    if (noteLines.length > 3) noteLines = noteLines.slice(-3);
    renderNote();
  }

  function clearNote() {
    if (!noteLines.length) return;
    noteLines = [];
    renderNote();
  }

  function renderNote() {
    const node = el("attach-note");
    if (!node) return;
    node.textContent = noteLines.join("\n");
    node.hidden = noteLines.length === 0;
  }

  function releaseThumb(item) {
    if (item.thumb) URL.revokeObjectURL(item.thumb);
    item.thumb = null;
    item.image = null;
  }

  // Record only which disclosure was accepted. A new recipient or
  // changed terms restore the full explanation. A preview or a removed
  // attachment never counts as a Send.
  const pictureTerms = "richos.pictureTerms";
  function explainPictures(disclosure, visible) {
    disclosure.hidden = !visible;
    if (!visible) return;
    const terms = disclosure.querySelector("span");
    if (!terms) return;
    terms.hidden = false;
    try { terms.hidden = localStorage.getItem(pictureTerms) === disclosure.textContent; }
    catch { /* Private storage off. Keep the full explanation visible. */ }
  }

  // ---- the tray -------------------------------------------------------------------------

  // Preview the checked bytes that Send will use, never an editor thumbnail,
  // clipboard item or subsequently modified file.
  async function inspectPicture(item, opener) {
    const tray = trayFor(composerKey(), false);
    const current = () => tray && tray === trayFor(composerKey(), false) && tray.items.includes(item);
    if (!current()) return;
    opener.disabled = true;
    try {
      const bytes = await bridge.invoke("attachment_thumbnail", {
        draftId: item.draftId, attachmentId: item.id, digest: item.sha256
      });
      if (!current() || !opener.isConnected) return;
      const dialog = document.createElement("dialog");
      dialog.className = "vision-preview";
      dialog.setAttribute("aria-label", item.name);
      const picture = document.createElement("img");
      picture.alt = item.name;
      const url = URL.createObjectURL(new Blob([bytes], {type: item.mediaType}));
      const done = document.createElement("button");
      done.className = "vision-show";
      done.type = "button";
      done.textContent = "Done";
      done.onclick = () => dialog.close();
      const remove = document.createElement("button");
      remove.type = "button";
      remove.textContent = "Remove";
      remove.onclick = () => {
        dialog.close();
        if (current()) removeItem(item.seq);
      };
      dialog.append(picture, done, remove);
      preview = { dialog, current };
      dialog.onclose = () => {
        if (preview?.dialog === dialog) preview = null;
        URL.revokeObjectURL(url);
        dialog.remove();
        if (opener.isConnected) opener.focus();
      };
      document.body.appendChild(dialog);
      picture.onerror = () => {
        dialog.close();
        if (current()) note(item.name + " couldn’t be previewed. Remove it and attach a fresh picture.");
      };
      picture.src = url;
      dialog.showModal();
    } catch {
      if (current()) note(item.name + " couldn’t be previewed. Remove it and attach a fresh picture.");
    } finally {
      opener.disabled = false;
    }
  }

  function chip(item) {
    const li = document.createElement("li");
    li.className = "attach-chip" + (item.state === "adding" ? " is-adding" : "");
    li.dataset.seq = String(item.seq);
    // The chip's edge is a non-text indicator (3:1) and `tests/attachments.js` measures it as
    // one. It deliberately does NOT carry `data-contrast-role="indicator"`: the walk would then
    // hold the NAME and SIZE inside it to 3:1 as well, and they are text he reads (4.5:1).

    const tile = document.createElement("span");
    tile.className = "attach-tile";
    tile.setAttribute("aria-hidden", "true");
    if (item.thumb) {
      const img = document.createElement("img");
      img.src = item.thumb;
      img.alt = "";
      tile.appendChild(img);
    } else if (item.folder) {
      tile.classList.add("is-folder");
      tile.innerHTML = FOLDER_ICON;
    } else {
      tile.textContent = extensionOf(item.name);
    }
    li.appendChild(tile);

    const text = document.createElement("span");
    text.className = "attach-text";
    const name = document.createElement("span");
    name.className = "attach-name";
    name.textContent = item.name;
    name.title = item.name;
    const meta = document.createElement("span");
    meta.className = "attach-meta";
    meta.textContent =
      item.state === "adding"
        ? "Adding…"
        : item.folder
          ? (item.label || "Folder") + " · " + (item.items === 1 ? "1 item" : item.items + " items")
          : (item.label || "File") + " · " + formatSize(item.size);
    text.appendChild(name);
    text.appendChild(meta);
    if (item.picture) {
      const inspect = document.createElement("button");
      inspect.type = "button";
      inspect.className = "vision-inspect";
      inspect.textContent = "Look at it";
      inspect.onclick = () => inspectPicture(item, inspect);
      text.appendChild(inspect);
    }
    li.appendChild(text);

    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "attach-remove";
    remove.setAttribute("aria-label", "Remove " + item.name);
    remove.title = "Remove";
    remove.disabled = item.state === "adding";
    const glyph = document.createElement("span");
    glyph.setAttribute("aria-hidden", "true");
    glyph.textContent = "×";
    remove.appendChild(glyph);
    remove.addEventListener("click", () => removeItem(item.seq));
    li.appendChild(remove);
    return li;
  }

  function render() {
    const key = composerKey();
    if (preview && !preview.current()) preview.dialog.close();
    if (!dirty && key === renderedKey) return;
    renderedKey = key;
    dirty = false;
    const zone = el("attach-tray");
    const list = el("attach-list");
    const hint = el("attach-drop");
    if (!zone || !list) return;
    const tray = trayFor(key, false);
    const items = tray ? tray.items : [];
    window.RichRedraw.rows(list, items.map(chip), row => row.dataset.seq, () => { dirty = true; render(); });
    list.hidden = items.length === 0;
    const disclosure = el("picture-sharing");
    if (disclosure) explainPictures(disclosure, items.some(i => i.picture));
    list.setAttribute("aria-label", items.length === 1 ? "1 file attached" : items.length + " files attached");
    if (hint) {
      hint.hidden = !(dragging && key);
      hint.textContent = hint.hidden ? "" : DROP_HINT;
    }
    zone.hidden = items.length === 0 && !(dragging && key);
  }

  function removeItem(seq) {
    const tray = trayFor(composerKey(), false);
    if (!tray) return;
    const at = tray.items.findIndex((i) => i.seq === seq);
    if (at < 0) return;
    const [item] = tray.items.splice(at, 1);
    releaseThumb(item);
    changed();
    // Keyboard focus stays in the tray rather than falling to the top of the document.
    const next = document.querySelector(".attach-chip .attach-remove:not([disabled])");
    (next || el("input")).focus();
    if (item.id) {
      bridge.invoke("discard_attachment", { draftId: item.draftId, attachmentId: item.id }).catch(() => {
        // Not his problem: the file was never sent, and the desk's seven-day sweep takes it.
      });
    }
  }

  function place(tray, item) {
    if (tray.items.length >= MAX_FILES) {
      note(item.name + ": " + TOO_MANY);
      return false;
    }
    item.draftId = tray.draftId;
    tray.items.push(item);
    changed();
    return true;
  }

  function settle(tray, item, answer) {
    item.id = answer.id;
    item.name = answer.name;
    item.label = answer.label;
    item.size = answer.size;
    item.sha256 = answer.sha256;
    item.mediaType = answer.mediaType;
    item.picture = /^image\//.test(answer.mediaType);
    item.folder = answer.mediaType === FOLDER_TYPE;
    item.items = typeof answer.items === "number" ? answer.items : 0;
    item.state = "ready";
    if (!/^image\//.test(answer.mediaType)) releaseThumb(item);
    changed();
  }

  function fail(tray, item, reason) {
    const at = tray.items.indexOf(item);
    if (at >= 0) tray.items.splice(at, 1);
    releaseThumb(item);
    note(item.name + ": " + (typeof reason === "string" && reason.trim() ? reason.trim() : "RichOS couldn't add this file. Nothing was attached."));
    changed();
  }

  // ---- paste ---------------------------------------------------------------------------

  async function addPasted(files) {
    const tray = trayFor(composerKey(), true);
    if (!tray) return;
    clearNote();
    for (const file of files) {
      const name = file.name || "Pasted file";
      if (file.size > MAX_FILE_BYTES) {
        note(name + ": " + TOO_LARGE);
        continue;
      }
      const item = {
        seq: ++nextSeq,
        id: null,
        name,
        label: "",
        size: file.size,
        sha256: null,
        state: "adding",
        thumb: /^image\//.test(file.type) ? URL.createObjectURL(file) : null,
      };
      if (!place(tray, item)) {
        releaseThumb(item);
        continue;
      }
      try {
        const bytes = new Uint8Array(await file.arrayBuffer());
        const answer = await bridge.invoke("attach_pasted_file", bytes, {
          headers: {
            "x-richos-draft": tray.draftId,
            "x-richos-attachment": freshId(),
            "x-richos-name": encodeURIComponent(name),
            "x-richos-type": file.type || "",
          },
        });
        settle(tray, item, answer);
      } catch (e) {
        fail(tray, item, e);
      }
    }
  }

  function editableElsewhere(target) {
    if (!target || target.id === "input") return false;
    const tag = target.tagName;
    return tag === "INPUT" || tag === "TEXTAREA" || target.isContentEditable;
  }

  // The home screen covers the composer, and while it does the composer has no key. Leaving
  // it focuses the composer, which is the moment the tray must be drawn again.
  document.addEventListener("focusin", () => render());

  document.addEventListener("paste", (e) => {
    const files = e.clipboardData ? Array.from(e.clipboardData.files || []) : [];
    if (!files.length || editableElsewhere(e.target) || !composerKey()) return;
    // A copied file also carries its name as text; the file is what he meant.
    e.preventDefault();
    addPasted(files);
  });

  // ---- drop ----------------------------------------------------------------------------

  async function addDropped(payload, key = composerKey()) {
    const tray = trayFor(key, true);
    if (!tray || !payload || !Array.isArray(payload.files)) return;
    clearNote();
    if (!payload.files.length) {
      note("RichOS couldn't read this file. Nothing was attached.");
      return;
    }
    for (const file of payload.files) {
      const item = { seq: ++nextSeq, id: null, name: file.name, label: "", size: 0, sha256: null, state: "adding", thumb: null };
      if (!place(tray, item)) continue;
      try {
        const answer = await bridge.invoke("attach_dropped_file", {
          draftId: tray.draftId,
          attachmentId: freshId(),
          drop: payload.drop,
          index: file.index,
        });
        // A repeated drop gets its own staging id. Keep the original chip and
        // release only the new copy. Different names or changed bytes still land.
        if (tray.items.some((other) => other.id && other.name === answer.name && other.sha256 === answer.sha256)) {
          await bridge.invoke("discard_attachment", { draftId: tray.draftId, attachmentId: answer.id }).catch(() => {});
          tray.items.splice(tray.items.indexOf(item), 1);
          note(answer.name + ATTACHED);
          changed();
          continue;
        }
        if (answer.mediaType.startsWith("image/")) {
          // The picker and drop share the same staged bytes. A failed decode
          // leaves the ordinary file chip available to send.
          try {
            const bytes = await bridge.invoke("attachment_thumbnail", {
              draftId: tray.draftId, attachmentId: answer.id, digest: answer.sha256,
            });
            const image = new Image();
            image.alt = "";
            image.src = item.thumb = URL.createObjectURL(new Blob([bytes], { type: answer.mediaType }));
            await image.decode();
            item.image = image;
          } catch { releaseThumb(item); }
        }
        settle(tray, item, answer);
      } catch (e) {
        fail(tray, item, e);
      }
    }
  }

  // ---- the plus: macOS's own file picker --------------------------------------------------

  /// The picker answers like a drop (`{ drop, files }`), or null when he cancels; a refusal to
  /// open it at all comes back as the shell's sentence, on the tray's line.
  async function addPicked() {
    // The active chat can change after the sheet closes and before its answer arrives.
    const pick = { key: composerKey() };
    if (!pick.key) return;
    pendingPicks.add(pick);
    let view = null;
    try {
      view = await bridge.invoke("attach_pick_files");
    } catch (e) {
      note(String(e));
      return;
    } finally {
      pendingPicks.delete(pick);
    }
    if (view && Array.isArray(view.files) && view.files.length) await addDropped(view, pick.key);
  }

  // ---- a file the thread produced (Add to chat, Output side panel PRD §12.7) --------------

  /// The sentence the panel says when a file is on the tray (PRD §6.7, "Action succeeded").
  const ATTACHED = " is attached to your next message.";

  /// **A file from the Output panel goes on the tray of the composer on screen**, through the
  /// same desk as a drop (`output_attach` in `mac_attachments.rs`): the page names the file's
  /// OUTPUT ID, never a path, and the desk's refusal comes back in its own words on the tray's
  /// line, with the file's name, exactly as a dropped file's does. A file already on the tray
  /// is not added twice. Answers `{ ok, sentence }` — what the panel says it did — or a null
  /// sentence when no composer is on screen to take it.
  async function addRecorded(entry) {
    const tray = trayFor(composerKey(), true);
    if (!tray || !entry || !entry.id) return { ok: false, sentence: null };
    clearNote();
    const name = entry.name || "This file";
    if (tray.items.some((i) => i.outputId === entry.id)) return { ok: true, sentence: name + ATTACHED };
    const item = { seq: ++nextSeq, id: null, name, label: "", size: 0, sha256: null, state: "adding", thumb: null, outputId: entry.id };
    if (!place(tray, item)) return { ok: false, sentence: noteLines[noteLines.length - 1] || null };
    try {
      const answer = await bridge.invoke("output_attach", { draftId: tray.draftId, attachmentId: freshId(), outputId: entry.id });
      settle(tray, item, answer);
      return { ok: true, sentence: item.name + ATTACHED };
    } catch (e) {
      fail(tray, item, e);
      return { ok: false, sentence: noteLines[noteLines.length - 1] || null };
    }
  }

  async function addGlance(requestId, chatKey) {
    const tray = trayFor(chatKey, true);
    if (!tray || composerKey() !== chatKey) return false;
    clearNote();
    const item = {
      seq: ++nextSeq, id: null, name: "RichGlance Capture.png",
      label: "", size: 0, sha256: null, state: "adding", thumb: null,
    };
    if (!place(tray, item)) return false;
    try {
      const answer = await bridge.invoke("glance_stage_attachment", {
        requestId, chatKey, draftId: tray.draftId, attachmentId: freshId(),
      });
      if (answer.preview && tray.items.includes(item)) {
        const bytes = Uint8Array.from(atob(answer.preview), (character) => character.charCodeAt(0));
        item.thumb = URL.createObjectURL(new Blob([bytes], { type: "image/png" }));
      }
      settle(tray, item, answer);
      return true;
    } catch (e) {
      fail(tray, item, e);
      return false;
    }
  }

  // A rail page can cover a perfectly valid draft. Leave that draft intact
  // and route each drag only to a composer the user can see.
  function dropTarget() {
    return (!window.RichNavRail || window.RichNavRail.page === "chats") && composerKey();
  }

  function setDragging(on) {
    if (dragging === on) return;
    dragging = on;
    dirty = true;
    render();
    const zone = el("composer-zone");
    if (zone) zone.classList.toggle("is-drop-target", on && !!composerKey());
  }

  // ---- the surface main.js talks to ------------------------------------------------------

  window.RichAttachments = {
    /// `composerKey()` names what the composer is writing TO — a thread id, or the entity
    /// draft key — or null when no composer is on screen. `onChange()` lets the shell re-read
    /// whether Send has something to send.
    init(opts) {
      bridge = opts.bridge;
      composerKey = opts.composerKey;
      onChange = opts.onChange || (() => {});
      window.addEventListener("richos:rail-page", () => setDragging(false));
      const explainDrop = () => window.RichSettings?.toast("Open a conversation first.");
      bridge.listen("rich://file-drag", ({ payload }) => {
        if (payload?.phase !== "enter") return setDragging(false);
        setDragging(!!dropTarget());
        if (window.RichHome?.isOpen() || window.RichNavRail?.page === "richfiles") explainDrop();
      });
      bridge.listen("rich://file-drop", ({ payload }) => {
        setDragging(false);
        if (dropTarget()) addDropped(payload);
        else explainDrop();
      });
      dirty = true;
      render();
    },
    /// Re-render for whatever the composer is now writing to. Cheap when nothing moved.
    sync() {
      render();
    },
    hasItems() {
      const tray = trayFor(composerKey(), false);
      return !!tray && tray.items.length > 0;
    },
    // A Send made before launch resolves takes the whole staging folder with it. The
    // next drop must get a fresh folder (committing a draft removes that folder).
    // On cancellation, put those items back alongside any newer files, in drop order.
    move(from, to) {
      // A temporary composer key can be reused before a picker has created any tray.
      for (const pick of pendingPicks) if (pick.key === from) pick.key = to;
      const tray = trays.get(from);
      if (!tray || from === to) return;
      trays.delete(from);
      const target = trays.get(to);
      if (target) {
        target.items = target.items.concat(tray.items).sort((a, b) => a.seq - b.seq);
        // Commit appends one block per draft. New drops must continue the
        // last returned draft or they jump ahead of the second held send.
        if (target.items.length) target.draftId = target.items[target.items.length - 1].draftId;
      } else {
        tray.key = to;
        trays.set(to, tray);
      }
      changed();
    },
    /// What Send needs: the tray for the composer on screen, or null when it holds nothing.
    forSend() {
      const tray = trayFor(composerKey(), false);
      if (!tray || !tray.items.length) return null;
      return {
        key: tray.key,
        drafts: [...new Set(tray.items.map(i => i.draftId))],
        busy: tray.items.some((i) => i.state !== "ready"),
        names: tray.items.map((i) => i.name),
        tray: { started: Date.now(), files: tray.items.map(i => ({
          name: i.name, kind: i.folder ? "folder" : i.picture ? "picture" : "file",
          items: i.items, bytes: i.size, ext: extensionOf(i.name),
          // sent() releases the object URL. Carry the decoded image itself.
          img: i.image || i.thumb && el("attach-list").querySelector(`[data-seq="${i.seq}"] .attach-tile img`),
        })) },
        attachments: tray.items.filter((i) => i.state === "ready").map((i) => ({ id: i.id, sha256: i.sha256, draftId: i.draftId })),
      };
    },
    /// Send committed these files: the tray empties and the next message gets a new folder.
    sent(key, draftId) {
      const tray = trays.get(key);
      if (!tray) return;
      const disclosure = el("picture-sharing");
      if (disclosure && tray.items.some(i => i.draftId === draftId && i.picture)) {
        try { localStorage.setItem(pictureTerms, disclosure.textContent); }
        catch { /* The next Send will explain again. */ }
      }
      tray.items.filter(i => i.draftId === draftId).forEach(releaseThumb);
      tray.items = tray.items.filter(i => i.draftId !== draftId);
      if (!tray.items.length) trays.delete(key);
      clearNote();
      changed();
    },
    /// The desk no longer holds these ids. They leave the tray, with a sentence each.
    forget(key, ids) {
      const tray = trays.get(key);
      if (!tray) return;
      const gone = tray.items.filter((i) => ids.includes(i.id));
      tray.items = tray.items.filter((i) => !ids.includes(i.id));
      gone.forEach((item) => {
        releaseThumb(item);
        note(item.name + GONE);
      });
      changed();
    },
    addRecorded,
    addGlance,
    /// The plus: the file picker, then the drop's road.
    pick: addPicked,
    note,
    STILL_ADDING,
  };
})();
