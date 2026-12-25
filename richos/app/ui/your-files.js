"use strict";
// Render the saved block in user messages. Keep the source path and
// all decisions about opening a file on the native side.
(function () {
  // The page of Rich's own card (`rich-files.js` PAGE), drawn a little wider so four letters stay
  // inside it (on Rich's card DOCX and XLSX stick out). The folder is made of the same two materials.
  const PAGE = '<svg viewBox="0 0 46 52" aria-hidden="true"><path class="pg" d="M.5 4.5a4 4 0 0 1 4-4H31L45.5 15v32.5a4 4 0 0 1-4 4h-37a4 4 0 0 1-4-4z"/><path class="fold" d="M31 .5V11a4 4 0 0 0 4 4h10.5z"/></svg>';
  const FOLDED = '<svg viewBox="-1 0 46 52" aria-hidden="true"><path class="fold" d="M2.5 14.5a4 4 0 0 1 4-4h9.2a4 4 0 0 1 2.9 1.2l4 4.3h14.9a4 4 0 0 1 4 4v6h-39z"/><path class="pg" d="M2.5 20.5h39v17a4 4 0 0 1-4 4h-31a4 4 0 0 1-4-4z"/></svg>';
  const GONE = "No longer on this Mac. It was moved or deleted.";
  const RISE_MS = 320;

  function node(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text != null) el.textContent = text;
    return el;
  }

  // The size as the message box says it (`attachments.js` formatSize). Never in bytes.
  function size(bytes) {
    if (bytes < 1024 * 1024) return Math.max(1, Math.round(bytes / 1024)) + " KB";
    const mb = bytes / (1024 * 1024);
    if (mb >= 1000) return (mb / 1024).toFixed(1) + " GB";
    return (mb < 10 ? mb.toFixed(1) : Math.round(mb)) + " MB";
  }

  // Keep this grammar in step with your_files.rs. A sentence with the
  // same heading is still prose unless the entire suffix matches.
  const media = {
    jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", gif: "image/gif",
    heic: "image/heic", heif: "image/heif", pdf: "application/pdf", txt: "text/plain",
    text: "text/plain", log: "text/plain", md: "text/markdown", markdown: "text/markdown", csv: "text/csv",
    docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  };
  const recordings = { mp4: "video/mp4", mov: "video/quicktime", m4v: "video/x-m4v",
    webm: "video/webm", m4a: "audio/mp4", mp3: "audio/mpeg", wav: "audio/wav" };

  function block(lines) {
    const n = lines.length - 1, head = lines[0], suffix = n === 1 ? "" : "s";
    if (n < 1 || n > 10) return null;
    const folder = head === "Folders on this Mac (" + n + " folder" + suffix + ", not copied; read them where they are):";
    const recording = head === "Attached on this Mac (" + n + " recording" + suffix + ", read where it is):" ||
      (n > 1 && head === "Attached on this Mac (" + n + " recordings, read where they are):");
    if (!folder && !recording && head !== "Attached on this Mac (" + n + " file" + suffix + ", saved by RichOS):" &&
        head !== "Attached from the phone (" + n + " file" + suffix + ", saved on this Mac):") return null;
    const files = [];
    for (const line of lines.slice(1)) {
      const m = (folder ? /^- (.+) \(folder, (0|[1-9]\d*) (items?)\)$/ : /^- (.+) \(([^()]+), ([1-9]\d*) bytes\)$/).exec(line);
      if (!m) return null;
      let path = m[1];
      if (recording) {
        try { path = JSON.parse(path); } catch { return null; }
      }
      if (typeof path !== "string" || !path.startsWith("/") || path.endsWith("/") || /\/\.{1,2}(\/|$)/.test(path)) return null;
      const name = path.slice(path.lastIndexOf("/") + 1);
      if (folder) {
        if (m[3] !== (m[2] === "1" ? "item" : "items")) return null;
        files.push({ name, kind: "folder", items: Number(m[2]) });
      } else {
        const ext = name.slice(name.lastIndexOf(".") + 1).toLowerCase();
        if (!name.includes(".")) return null;
        if (!recording && !/\/attachments\/[^/]+\/[^/]+\/[^/]+$/.test(path)) return null;
        if ((recording ? recordings : media)[ext] !== m[2] &&
            !(!recording && /^hei[cf]$/.test(ext) && /^image\/hei[cf]$/.test(m[2]))) return null;
        files.push({ name, kind: m[2].startsWith("image/") ? "picture" : "file",
          bytes: Number(m[3]), mime: m[2], ext: ext.slice(0, 4).toUpperCase() });
      }
    }
    return files;
  }

  function read(text) {
    const files = [];
    let words = String(text || "");
    while (words) {
      const at = words.lastIndexOf("\n\n");
      const tail = words.slice(at < 0 ? 0 : at + 2);
      if (!/^(Attached |Folders )/.test(tail)) break;
      const found = block(tail.split("\n"));
      if (!found || found.length + files.length > 10) break;
      files.unshift(...found);
      words = at < 0 ? "" : words.slice(0, at);
    }
    return { words, files };
  }

  // Copy gives his words; a message with no words gives the names.
  function copyText(sent) {
    return sent.words || sent.files.map((f) => f.name).join("\n");
  }

  // A long name keeps its beginning and its end, cut between words, because the version and the
  // date are at the end. The whole name is the button's tooltip and its spoken name.
  function short(name) {
    if (name.length <= 50) return name;
    const head = name.slice(0, 26), tail = name.slice(-26);
    const a = head.lastIndexOf(" "), b = tail.indexOf(" ");
    return (a > 9 ? head.slice(0, a) : head) + " … " + (b >= 0 && b < 14 ? tail.slice(b + 1) : tail);
  }

  const messages = new WeakMap();
  let lastAction = "";
  const stateOf = f => f.state || "ready";
  const invoke = (f, action) => window.RichBridge.invoke("user_file", { ...f.address, action });

  // Status and picture replies can change layout just like a timeline
  // redraw. Keep the last paint for this message until the press lands.
  function refresh(sent) {
    const el = sent.element;
    if (!el?.isConnected || window.RichRedraw?.defer(el, () => refresh(sent), sent)) return;
    const list = el.firstChild;
    if (el.classList.contains("yf-pictures") &&
        (sent.files.some(f => f.state === "refused") || (sent.files.length === 1 && sent.files[0].state === "missing"))) {
      el.replaceWith(render(sent));
      return;
    }
    for (const child of Array.from(list.children)) child.__paint();
    const sorted = [...list.children].sort((a,b) => a.__file.position - b.__file.position);
    sorted.forEach((child, i) => { if (list.children[i] !== child) list.insertBefore(child, list.children[i]); });
  }

  function set(f, state) {
    f.state = state;
    refresh(f.sent);
  }

  async function press(f, action) {
    if (!f.address || f.busy || ["opening", "missing", "refused"].includes(stateOf(f))) return;
    f.busy = true;
    const since = performance.now();
    if (action === "open") set(f, "opening");
    try {
      await invoke(f, action);
      lastAction = action + " succeeded";
      if (action === "open") setTimeout(() => set(f, "ready"), Math.max(0, 600 - (performance.now() - since)));
      else set(f, "ready");
    } catch (error) {
      const gone = String(error) === GONE;
      lastAction = action + (gone ? " missing" : " failed");
      set(f, gone ? "missing" : "failed");
    } finally { f.busy = false; }
  }

  // No source URL in the DOM. Decode a verified picture off the layout
  // path and release its object URL once the image owns the pixels.
  async function preview(f) {
    try {
      const bytes = await invoke(f, "preview");
      const img = node("img");
      img.alt = "";
      const url = URL.createObjectURL(new Blob([bytes], {type: f.mime}));
      try {
        img.src = url;
        await img.decode();
        f.img = img;
      } finally { URL.revokeObjectURL(url); }
      refresh(f.sent);
    } catch (error) {
      if (String(error) === GONE) set(f, "missing");
      else if (!f.img?.naturalWidth) { f.noPreview = true; refresh(f.sent); }
    }
  }

  // A completed reply replaces the live item with a ledger projection.
  // Keep its decoded pixels and in-flight preview only for the same message.
  function carry(previous, current) {
    const sent = messages.get(previous);
    if (sent?.files.length && !previous.pending && previous.threadId === current.threadId &&
        previous.turnId === current.turnId && previous.text === current.text) {
      messages.set(current, sent);
    }
  }

  function forMessage(item, owner) {
    if (messages.has(owner)) return messages.get(owner);
    const sent = item.tray && !item.tray.order ? { words: item.text, files: item.tray.files.map(f => ({...f})) } : read(item.text);
    sent.started = item.tray?.started;
    if (!sent.started && item.pending) sent.started = item.createdAt;
    messages.set(owner, sent);
    if (!sent.files.length) return sent;
    const address = {threadId: item.threadId, turnId: item.turnId};
    sent.files.forEach((f,index) => {
      f.sent = sent;
      f.position = item.tray?.order?.[index] ?? index;
      // The tray may interleave folders and pictures. The saved block
      // groups by type, so match its entry back to the original tray slot.
      const staged = item.tray?.files[f.position];
      if (f.kind === "picture" && staged?.img) f.img = staged.img;
      if (!item.pending) f.address = { ...address, index };
    });
    const byIndex = sent.files.slice();
    sent.files.sort((a,b) => a.position - b.position);
    if (!item.pending) window.RichBridge.invoke("user_files", address).then(rows => {
      if (rows.length !== sent.files.length) return;
      rows.forEach(({position, missing, refused}, index) => {
        const f = byIndex[index];
        f.position = position;
        if (missing || refused) f.state = missing ? "missing" : "refused";
        else if (f.kind === "picture") preview(f);
      });
      sent.files.sort((a,b) => a.position - b.position);
      refresh(sent);
    }).catch(() => { lastAction = "status unavailable"; });
    return sent;
  }

  const factOf = (f) => (f.kind === "folder" ? (f.items === 1 ? "1 item" : f.items + " items") : size(f.bytes));
  const lineOf = (f, s) => (s === "missing" ? GONE : s === "opening" ? "Opening…" :
    s === "refused" ? "This file can’t be opened safely." : s === "failed" ? "Couldn’t open this file." : factOf(f));

  function finderButton(f) {
    const b = node("button", "yf-finder", "Show in Finder");
    b.type = "button";
    b.setAttribute("aria-label", "Show " + f.name + " in Finder");
    b.disabled = !f.address;
    b.addEventListener("click", () => press(f, "reveal"));
    return b;
  }

  function mainButton(f, cls) {
    const b = node("button", cls);
    b.type = "button";
    b.title = f.name;
    b.addEventListener("click", () => press(f, "open"));
    return b;
  }

  function name(b, f, s) {
    b.setAttribute("aria-label", (s === "missing" ? "" : f.kind === "folder" ? "Show in Finder: " : "Open ") + f.name + ", " + lineOf(f, s));
    b.disabled = !f.address || s === "missing" || s === "refused";
    b.setAttribute("aria-disabled", String(b.disabled));
  }

  // A file or a folder: the page, the name, one fact. A picture among files shows itself where the
  // page would be, as it does in the message box.
  function card(f) {
    const el = node("div", "yf-item yf-card");
    el.setAttribute("role", "listitem");
    const main = mainButton(f, "yf-main");
    const glyph = node("span", "yf-glyph");
    const text = node("span", "yf-text");
    const fact = node("span", "yf-fact");
    const under = node("span", "yf-under");
    const label = node("span", "yf-name", short(f.name));
    // The button lies over the whole card and carries the spoken name, so the words it covers are
    // not said twice. Show in Finder stands on the size's own line, above it.
    for (const part of [glyph, label, fact]) part.setAttribute("aria-hidden", "true");
    under.appendChild(fact);
    if (f.kind !== "folder") under.appendChild(finderButton(f));
    text.append(label, under);
    el.append(main, glyph, text);
    el.__file = f;
    el.__paint = () => {
      const s = stateOf(f);
      el.dataset.s = s;
      fact.textContent = lineOf(f, s);
      name(main, f, s);
      if (f.img && s !== "missing" && s !== "refused") {
        glyph.replaceChildren(f.img);
        glyph.classList.add("is-picture");
        return;
      }
      glyph.classList.remove("is-picture");
      glyph.innerHTML = f.kind === "folder" ? FOLDED : PAGE;
      // Declared 14px and skippable, as on Rich's card: the name beside it ends in the same letters.
      if (f.kind !== "folder") glyph.appendChild(node("span", "yf-ext", f.ext));
    };
    el.__paint();
    return el;
  }

  // Pictures and nothing else: they are shown as pictures, with one line under them all. The line
  // counts them; with the pointer or the keyboard on a picture it gives that picture's name and size.
  function pictures(files, list) {
    const line = node("p", "yf-line");
    const total = files.reduce((n, f) => n + f.bytes, 0);
    const label = node("span", "yf-line-name");
    const fact = node("span", "yf-line-fact");
    line.append(label, fact);
    let shown = files.length === 1 ? files[0] : null;
    const say = () => {
      const s = shown ? stateOf(shown) : "ready";
      label.textContent = shown ? shown.name : files.length + " pictures";
      fact.textContent = shown ? (s === "missing" ? "No longer on this Mac" : lineOf(shown, s)) : size(total);
    };
    for (const f of files) {
      const el = node("div", "yf-item yf-pic");
      el.setAttribute("role", "listitem");
      const main = mainButton(f, "yf-main");
      main.append(node("span", "yf-pic-gone", "No longer on this Mac"));
      el.append(main, finderButton(f));
      el.__file = f;
      el.__paint = () => {
        const s = stateOf(f);
        el.dataset.s = s;
        name(main, f, s);
        if (f.img && f.img.parentNode !== main) {
          const old = main.querySelector("img");
          if (old) old.replaceWith(f.img);
          else main.prepend(f.img);
        }
        if (f.noPreview && !main.querySelector(".yf-alt")) main.append(node("span", "yf-alt", f.name));
        say();
      };
      if (files.length > 1) {
        const over = () => { shown = f; say(); };
        const off = () => { shown = null; say(); };
        el.addEventListener("mouseenter", over);
        el.addEventListener("mouseleave", off);
        el.addEventListener("focusin", over);
        el.addEventListener("focusout", off);
      }
      list.appendChild(el);
      el.__paint();
    }
    say();
    return line;
  }

  function render(sent) {
    const files = sent.files;
    const only = files.every((f) => f.kind === "picture" && f.state !== "refused") && !(files.length === 1 && stateOf(files[0]) === "missing");
    const el = node("div", "yf " + (only ? "yf-pictures" : "yf-files"));
    sent.element = el;
    el.dataset.n = String(files.length);
    el.style.setProperty("--n", files.length === 4 ? 2 : Math.min(3, files.length));
    const list = node("div", "yf-list");
    list.setAttribute("role", "list");
    list.setAttribute("aria-label", files.length === 1 ? "1 file you attached" : files.length + " files you attached");
    el.appendChild(list);
    if (only) el.appendChild(pictures(files, list));
    else for (const f of files) list.appendChild(card(f));

    // Just sent: the cards come up out of the message box, once, in the order they had there. The
    // turn is drawn again while Rich answers, so the start is kept and carried, never restarted.
    const since = sent.started ? Date.now() - sent.started : Infinity;
    if (since < RISE_MS + 40 * files.length) {
      [...list.children].forEach((c, i) => {
        c.classList.add("is-rising");
        c.style.setProperty("--rise-delay", 40 * i - since + "ms");
      });
    }
    return el;
  }

  window.YourFiles = { read, forMessage, carry, render, copyText, lastAction: () => lastAction };
})();
