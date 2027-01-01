"use strict";
// THE PAGES OF RICHMEET, RICHPLACE, RICHVISION AND RICHEXPORT (design rounds 177.1 and 177.2; the
// CEO's pick, 2027-01-01), reached from the navigation rail or the three dots on it.
//
// They are RichGlance's page: its two columns, its facts, its card and its buttons (`.gp-*`). The
// first three tools are used by talking to Rich, so their button and their sentences do one thing:
// they open the chat with the words in the message box (`RichOfferWords`, main.js). Nothing is sent.
// Every other control is one the app has:
//   RichMeet    RichBrief's settings (the calendar Rich may invite guests from), where RichBrief is
//   RichPlace   whether Codex is signed in to ChatGPT (`codex_reviews_status`)
//   RichVision  Settings, RichVision (`vision-settings.js`): what is allowed, how to end it and what
//               shows meanwhile
//   RichExport  its download and its repository on GitHub, two addresses `opener.rs` knows
(function () {
  const bridge = window.RichBridge, rail = window.RichNavRail;
  if (!bridge || !rail) return;
  const $ = (id) => document.getElementById(id);
  // As `opener.rs` holds them: an address without its scheme.
  const GITHUB = "github.com/RichSpark/RichExport-GPT-Exporter";
  const DOWNLOAD = GITHUB + "/archive/refs/heads/main.zip";
  const ICON = { meet: "richmeet", place: "richplace", vision: "richvision", export: "richexport" };
  const svg = (d, w = 2) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
  const I = {
    chat: '<path d="M21 12a8 8 0 0 1-8 8H4l2.2-3A8 8 0 1 1 21 12Z"/>', right: '<path d="M5 12h14M13 6l6 6-6 6"/>', out: '<path d="M7 17 17 7M8 7h9v9"/>',
    down: '<path d="M12 4v11M7 11l5 5 5-5M5 20h14"/>', check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
    link: '<path d="M10 14a4.5 4.5 0 0 0 6.4 0l3-3A4.5 4.5 0 0 0 13 4.6l-1 1"/><path d="M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1-1"/>',
    picture: '<rect x="3.5" y="5" width="17" height="14" rx="2"/><circle cx="8.8" cy="10" r="1.4"/><path d="m4.5 17 4.7-4 3.3 2.7 3.5-3.4 4 3.7"/>',
    calendar: '<rect x="4" y="5.5" width="16" height="14.5" rx="2"/><path d="M4 10h16M8.5 3.5v4M15.5 3.5v4"/>', note: '<path d="M6 3.5h8l4.5 4.5v12.5H6z"/><path d="M9.5 12h5.5M9.5 16h5.5"/>',
    plan: '<path d="M4 4h16v16H4z"/><path d="M4 11h7M11 4v3.5M11 14v6M15.5 11H20"/>', people: '<circle cx="9" cy="8.5" r="3.2"/><path d="M3 19.5a6 6 0 0 1 12 0M15.5 5.6a3.2 3.2 0 0 1 0 5.8M17.5 14.3a6 6 0 0 1 3.5 5.2"/>',
    film: '<rect x="3" y="6" width="12.5" height="12" rx="2"/><path d="m15.5 10.5 5.5-3v9l-5.5-3"/>', again: '<path d="M20 12a8 8 0 1 1-2.5-5.8"/><path d="M20 3.5v5h-5"/>',
    hand: '<path d="M6 3.5 19 12l-5.8 1.3L10 19z"/>', shield: '<path d="M12 3.5 19 6v5.5c0 4.3-2.9 7.3-7 9-4.1-1.7-7-4.7-7-9V6z"/><path d="m9 12 2.2 2.2L15.2 10"/>',
    folder: '<path d="M3.5 7a2 2 0 0 1 2-2h4l2 2.5h7a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z"/>', clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  };
  const HINT = "Press one to put it in your message box. You send it.";
  const fact = (icon, name, text, attr = "") => `<div class="gp-fact"${attr}><span class="gp-fi">${svg(I[icon])}</span><div><b>${name}</b><span>${text}</span></div></div>`;
  const say = (text) => `<button type="button" class="tp-say" data-say="${text}"><span>${text}</span>${svg(I.right)}</button>`;
  const row = (name, text, below = "") => `<div class="gp-row tp-row"><b>${name}</b><span class="sub">${text}</span>${below}</div>`;
  const ask = (label, start) => `<button type="button" class="gp-btn gp-btn-gold" data-say="${start}">${svg(I.chat)}${label}</button>`;
  /// The sentences, the one line that says what a press does and whatever else belongs in this card.
  const askCard = (k, title, sentences, more = "") => `<section class="gp-set" aria-labelledby="${k}-ask-t"><div class="gp-set-h"><h2 id="${k}-ask-t">${title}</h2></div>
    <div class="tp-says">${sentences.map(say).join("")}</div>${more}
    <div class="gp-foot"><p role="status" class="tp-told">${HINT}</p></div></section>`;

  const PAGES = {
    meet: { name: "RichMeet",
      lede: "Video calls that Rich sets up for you",
      body: "Tell Rich who the call is with and when it is. <b>He gives you one link for up to two guests.</b> It opens in their browser without an account or a download. They wait there until you let them in.",
      act: ask("Ask Rich for a call", "Host a video call for me with "), cap: "now or at a set time",
      facts: [["link", "One link that stays the same", "Rich opens your side when you want to start. Move the call or rename it and the link still works."],
        ["picture", "An opening while your guests wait", "A title and a note, a picture or a silent video, for both or just for one. If Rich writes it, you see it first."],
        ["calendar", "Changed in one sentence", "Ask Rich to move, rename or cancel a call. If he can change its calendar event too, one press on a card changes both."],
        ["note", "Notes from RichBrief", "When you open the call, RichBrief offers to take notes. Rich can answer questions about it afterward.", " data-brief"]],
      side: () => askCard("meet", "Say it to Rich", ["Host a video call with Dana right now", "Set up a call with Lee and Sam on Thursday at 3 PM", "Which video calls are coming up?", "Move my call with Lee to 4 PM", "Cancel my call with Dana"]) +
        `<section class="gp-set" aria-labelledby="meet-cal-t" data-brief><div class="gp-set-h"><h2 id="meet-cal-t">Inviting your guests</h2></div>` +
        row("Through your Outlook calendar", "Rich invites them if you let him manage its events. Otherwise he gives you the link to send yourself.", `<button type="button" class="gp-btn" data-go="brief">${svg(I.calendar)}RichBrief settings</button>`) + "</section>" },
    place: { name: "RichPlace",
      lede: "See your place before you change it",
      body: "Ask Rich to plan, redesign, furnish, decorate or film a place. <b>Give him plans, photos, measurements or just a description.</b> He asks what he needs to know at the start, his team does the rest and you get the files in the same chat.",
      act: ask("Ask Rich for a design", "Redesign this place for me: "), cap: "a plan or a photo helps",
      facts: [["plan", "Your real place, rebuilt in 3D", "The team works from your plans, photos and measurements and tells you where it had to guess."],
        ["people", "Designed around your day", "Rich asks who uses the place, how you use it and what has to stay."],
        ["film", "Pictures or a film", "See the finished place from where you would stand or go through it in a silent film."],
        ["again", "Change it later", "Ask in the same chat. The team carries on from what it already made."]],
      side: () => askCard("place", "Say it to Rich", ["Redesign my home office from this plan", "Furnish our living room and keep the piano", "Will a table for ten fit in this meeting room?", "Make a film that goes through our new office"]) +
        `<section class="gp-set" aria-labelledby="place-know-t"><div class="gp-set-h"><h2 id="place-know-t">Good to know</h2></div>` +
        row("How long it takes", "A film can take most of a day. More realistic light and reflections add hours on your Mac, so Rich uses the fast way unless you choose otherwise.") +
        row("Where your plans and photos go", "To Anthropic, like everything you attach in a chat.") +
        `<div class="gp-row"><b>Generated pictures</b><span class="sub" id="place-codex" role="status"></span></div></section>` },
    vision: { name: "RichVision",
      lede: "Rich does the clicking and typing on your Mac",
      body: "Tell Rich in one sentence what to do, such as filling in a form, comparing two web pages in a new document or measuring a distance on a map. <b>After your okay he works in the apps the job needs</b> and reports back in the chat.",
      act: ask("Give Rich a job", "On my Mac, "), cap: "macOS 14 or later",
      facts: [["hand", "Your Mac is yours at any moment", "Touch the mouse and Rich waits until it’s still. Click or press a key and he pauses until you press Continue. Stop or Esc twice ends the job."],
        ["shield", "A second okay when it matters", "Rich asks again before he sends, buys, pays for or permanently deletes anything. Once you’ve allowed jobs for a time or always, an email you told him to send goes out without it."],
        ["picture", "Pictures of a window", "Ask for screenshots of an app’s window. They’re in Pictures/RichVision and in the Output panel."]],
      side: () => askCard("vision", "Say it to Rich", ["Fill in the form in Safari with our office address", "Compare these two web pages in a new document", "Measure the distance to the airport on the map"]) +
        `<section class="gp-set" aria-labelledby="vision-set-t"><div class="gp-set-h"><h2 id="vision-set-t">RichVision settings</h2></div>
        <div class="gp-row"><div class="gp-row-h tp-row-side"><div><b>Using your Mac</b><span class="sub" id="vision-now" role="status"></span></div><button type="button" class="gp-btn" id="vision-end" hidden>Ask before each job</button></div><p class="gp-err" id="vision-error" role="alert" hidden></p></div>
        <div class="gp-row"><b id="vision-show-l">While Rich has your pointer, show</b><div class="gp-seg" role="group" aria-labelledby="vision-show-l">${window.RichVisionSettings.FORMS.map(([f, n]) => `<button type="button" class="gp-btn" data-show="${f}" aria-pressed="false">${svg(I.check, 2.4)}${n}</button>`).join("")}</div></div>
        <div class="gp-foot"><p>The eye on your pointer always shows that Rich has it. Pictures and text from the apps he works in go to Anthropic.</p></div></section>` },
    export: { name: "RichExport",
      lede: "Your ChatGPT conversations as files you can search and keep",
      body: `RichExport GPT Exporter is an extension for Chrome. <b>It saves one chat, everything or only what is new and updated</b> as Markdown, which is plain text that opens anywhere and is ready for Obsidian. More info: <a class="rp-more" href="#richexport-github" data-open="${GITHUB}" title="${GITHUB}">GitHub${svg(I.out)}</a>`,
      act: `<a class="gp-btn gp-btn-gold" id="export-get" href="#richexport-download" data-open="${DOWNLOAD}" title="${DOWNLOAD}">${svg(I.down)}Download RichExport</a>`,
      cap: "free · open-source",
      facts: [["again", "Only what changed", "It remembers what you exported. Next time, Export new and updated picks up just the rest."],
        ["folder", "Your projects become folders", "Chats from a ChatGPT project are saved in a folder with its name and share a tag in Obsidian."],
        ["note", "Small files with a way back", "Together they are 3 to 4 times smaller than ChatGPT’s own export. Each one links to its conversation."],
        ["clock", "Long exports can wait", "It reads a chat about every six seconds, so a thousand take around two hours. Pause and resume whenever you like."]],
      side: () => `<section class="gp-set" aria-labelledby="export-in-t"><div class="gp-set-h"><h2 id="export-in-t">Add it to Chrome</h2></div><ol class="tp-steps">
        <li><i aria-hidden="true">1</i><div><b>Download RichExport and unzip it</b><span>Put the folder somewhere it can stay. Chrome loads RichExport from it.</span></div></li>
        <li><i aria-hidden="true">2</i><div><b>Open chrome://extensions in Chrome</b><span>Turn on Developer mode there.</span></div></li>
        <li><i aria-hidden="true">3</i><div><b>Press Load unpacked</b><span>In the folder, open <b>richexport</b> and choose <b>extension</b>.</span></div></li>
        <li><i aria-hidden="true">4</i><div><b>Reload your ChatGPT tab</b><span>Then open RichExport from Chrome’s Extensions menu and choose what to export.</span></div></li></ol>
        <div class="gp-foot"><p>Turn RichExport off in Chrome when you’re done: ChatGPT’s pages load faster without it. Your settings and export history stay.</p></div></section>` },
  };

  const shown = { meet: brief, place: codex, vision: () => window.RichVisionSettings.read() };
  let after = $("richpass-page");
  for (const [k, p] of Object.entries(PAGES)) {
    const s = document.createElement("section");
    s.id = k + "-page"; s.className = "tool-page"; s.hidden = true; s.setAttribute("aria-labelledby", k + "-title");
    s.innerHTML = `<div class="gp-col"><div class="gp-two"><div class="gp-about">
      <div class="app-title app-title--page"><img class="app-title-icon" src="assets/app-icons/${ICON[k]}-128.png" alt=""><h1 class="app-title-name" id="${k}-title" tabindex="-1">${p.name}</h1></div>
      <p class="gp-lede">${p.lede}</p><p class="gp-body">${p.body}</p><div class="gp-dl">${p.act}<span class="gp-cap">${p.cap}</span></div>
      <div class="gp-facts">${p.facts.map((f) => fact(...f)).join("")}</div></div><div class="tp-side">${p.side()}</div></div></div>`;
    after.after(s); after = s;
    rail.registerToolPage(k, p.name, s, { onShow() { s.scrollTop = 0; told(s); shown[k]?.(); } });
    s.addEventListener("click", (e) => {
      const b = e.target.closest("[data-say], [data-go], [data-open]");
      if (!b) return;
      if (b.dataset.say) {
        if (!window.RichOfferWords(b.dataset.say)) told(s, "Finish the message in your message box first.");
      } else if (b.dataset.go === "brief") {
        rail.showPage("brief");
        $("cc-settings").click();
      } else {
        e.preventDefault();
        const target = b.dataset.open;
        bridge.invoke("open_external", { target }).catch(() => window.RichSettings?.toast?.("Open " + target + " in your browser."));
      }
    });
  }

  /// The line under the sentences: what a press does, or why this one did nothing.
  function told(s, text) {
    const n = s.querySelector(".tp-told");
    if (!n) return;
    n.classList.remove("is-told");
    if (text) void n.offsetWidth; // pressed again, it moves again
    n.textContent = text || HINT;
    n.classList.toggle("is-told", !!text);
  }

  // ---- RichMeet: what it has from RichBrief, where the app offers RichBrief ------------------------
  function brief() {
    for (const n of $("meet-page").querySelectorAll("[data-brief]")) n.hidden = $("nr-brief").hidden;
  }

  // ---- RichPlace: can it use generated pictures ------------------------------------------------
  async function codex() {
    let st = null;
    try { st = await bridge.invoke("codex_reviews_status", {}); } catch (e) { /* said as not ready */ }
    $("place-codex").textContent = st && st.codex === "ready"
      ? "Codex on this Mac is signed in to ChatGPT, so Rich can use them. He asks first which of your plans and photos may go to OpenAI."
      : "Rich can use them once Codex on this Mac is signed in to ChatGPT. He asks first which of your plans and photos may go to OpenAI.";
  }

  // ---- RichVision: what Settings, RichVision says and does ----------------------------------------
  window.addEventListener("richos:vision-allowed", ({ detail: s }) => {
    $("vision-now").textContent = s.allowed === "always" ? "Rich always uses your Mac without asking."
      : s.allowed === "time" ? "Rich uses your Mac without asking until " + s.until + "."
        : "Rich asks before each job. You can allow that job, every job for a time or every job always.";
    $("vision-end").hidden = s.allowed === "no";
    for (const b of $("vision-page").querySelectorAll("[data-show]")) b.setAttribute("aria-pressed", String(b.dataset.show === s.show));
  });
  $("vision-page").addEventListener("click", async (e) => {
    const b = e.target.closest("[data-show], #vision-end");
    if (!b) return;
    $("vision-error").hidden = true;
    try {
      if (!b.dataset.show) await bridge.invoke("vision_ask_each_job", {});
      else if (!await bridge.invoke("vision_show", { what: b.dataset.show })) throw "RichOS couldn’t save this. Press it once more.";
    } catch (err) {
      $("vision-error").textContent = String(err);
      $("vision-error").hidden = false;
    }
    await window.RichVisionSettings.read();
    // The button goes with the permission. The keyboard stays on the page.
    if (b.hidden) $("vision-title").focus({ preventScroll: true });
  });
})();
