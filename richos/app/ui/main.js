// RichOS web UI — the v1 "talk to Rich" chat surface.
//
// Built to the design lead's v1 front-end UX direction.
// Consumes the streaming contract in app/STREAMING.md and the Tauri commands in
// app/src-tauri/src/main.rs. Deliberately dependency-free (no build step, no framework) —
// mirrors the runtime spine's own "thin surface" philosophy.
//
// Talks ONLY to `window.RichBridge` (never `window.__TAURI__` directly), so the exact same
// code path runs against the real Tauri shell and against `mock.js`'s dev harness.
"use strict";

// ---------------------------------------------------------------------------------------
// Bridge — real Tauri if present, else the mock harness already installed by mock.js.
// ---------------------------------------------------------------------------------------
if (!window.RichBridge) {
  const invoke = window.__TAURI__.core.invoke;
  const listen = window.__TAURI__.event.listen;
  window.RichBridge = {
    isMock: false,
    // `options` carries the headers of a raw-bytes call (a pasted file, `attachments.js`);
    // every other call passes two arguments and is unchanged.
    invoke: (cmd, args, options) => invoke(cmd, args, options),
    listen: (name, cb) => listen(name, cb),
  };
}
const Bridge = window.RichBridge;
const callQuestions = new Map();

// ---------------------------------------------------------------------------------------
// PATHS AND URLS BREAK AT THEIR OWN JOINTS, not mid-word (audit D7, 2026-09-17). A path or
// URL carries no spaces, so it is one long "word" to the browser's line-breaker: left to
// `overflow-wrap: anywhere` (or the older `word-break: break-all`) it slices wherever a line
// happens to end, which is how the update-server URL split into `…/githubus` / `ercontent.com`
// and the memory corpus path split into `…Ric` / `hOS/corpus` on the same nightly. A person
// reading a path reads it in its segments, so the break has to land on a character that
// already separates them — `/`, `.`, `-`, `_` — and nowhere else.
//
// `<wbr>` is the right tool rather than more CSS: a real, zero-width break opportunity the
// browser only takes if the line actually needs it, so a path short enough to fit renders
// with no visible change. `overflow-wrap: anywhere` stays on the CSS side as the fallback
// for the one case `<wbr>` cannot help — a long run with NO separator in it at all (the
// positive control in `tests/appearance.js`: a string with no separators still has to wrap
// somewhere rather than overflow its box).
const PATH_BREAK_CHARS = /([/.\-_])/;
function wrapPathText(text) {
  const frag = document.createDocumentFragment();
  const parts = String(text == null ? "" : text).split(PATH_BREAK_CHARS);
  for (const part of parts) {
    if (part === "") continue;
    frag.appendChild(document.createTextNode(part));
    if (part.length === 1 && PATH_BREAK_CHARS.test(part)) frag.appendChild(document.createElement("wbr"));
  }
  return frag;
}
window.RichWrapPath = wrapPathText;

// ---------------------------------------------------------------------------------------
// DOM refs
// ---------------------------------------------------------------------------------------
const el = (id) => document.getElementById(id);
const railEl = el("rail");
const railNavEl = el("rail-nav");
const railScrimEl = el("rail-scrim");
const railToggleBtn = el("rail-toggle");
const railDrawerCloseBtn = el("rail-drawer-close");
const railResizerEl = el("rail-resizer");
const railCompanyEl = el("rail-company");
const scopeEntityEl = el("scope-entity");
const scopeSepEl = el("scope-sep");
const scopeThreadEl = el("scope-thread");
const entityViewEl = el("entity-view");
const unboundViewEl = el("unbound-view");
const composerScopeEl = el("composer-scope");
const composerBlockedEl = el("composer-blocked");
const searchOverlayEl = el("search-overlay");
const searchInputEl = el("search-input");
const searchResultsEl = el("search-results");
const entityPickerEl = el("entity-picker");
/// The first-run company question's "Not now" and the line saying what it costs (D5).
const entityPickerDeferEl = el("entity-picker-defer");
const entityPickerDeferNoteEl = el("entity-picker-defer-note");
const entityPickerLaterEl = el("entity-picker-later");
const entityPickerListEl = el("entity-picker-list");
const entityPickerTitleEl = el("entity-picker-title");
const entityPickerNoteEl = el("entity-picker-note");
const entityAddEl = el("entity-add");
const entityAddLeadEl = el("entity-add-lead");
const entityAddNameEl = el("entity-add-name");
const entityAddFolderEl = el("entity-add-folder");
const entityAddErrorEl = el("entity-add-error");
const entityAddGoEl = el("entity-add-go");
const entityAddCancelEl = el("entity-add-cancel");
const railNewThreadBtn = el("rail-new-thread");
const newChatMenuEl = el("new-chat-menu");
const railTipEl = el("rail-tip");
const chooseCompanyRowEl = el("composer-choose-company");
const chooseCompanyBtnEl = el("choose-company-btn");
const memorySetupEl = el("memory-setup");
const memorySetupTitleEl = el("memory-setup-title");
const memorySetupNoteEl = el("memory-setup-note");
const memorySetupLocationEl = el("memory-setup-location");
const memorySetupGoEl = el("memory-setup-go");
const memorySetupLaterEl = el("memory-setup-later");
const memorySetupCloseEl = el("memory-setup-close");
const setupSheetEl = el("setup-sheet");
const setupTitleEl = el("setup-title");
const setupNoteEl = el("setup-note");
const setupItemsEl = el("setup-items");
const setupAccountEl = el("setup-account");
const setupProgressEl = el("setup-progress");
const setupErrorEl = el("setup-error");
const setupGoEl = el("setup-go");
const setupLaterEl = el("setup-later");
const setupCloseEl = el("setup-close");
const setupPanelEl = el("setup-panel");
const setupRichLineEl = el("setup-rich-line");
const setupRichTextEl = el("setup-rich-text");
const setupRichAvatarEl = el("setup-rich-avatar");
const setupStepsEl = el("setup-steps");
const setupSuiteEl = el("setup-suite");
const setupStartEl = el("setup-start");
const voiceHintEl = el("voice-hint");
const threadMenuEl = el("thread-menu");
const messagesEl = el("messages");
const conversationEl = el("conversation");
const composerEl = el("composer");
/// Round 51's one box (`#input-shell`) and the plus.
const inputShellEl = el("input-shell");
const attachAddBtn = el("attach-add");
/// Talk to Rich's three places (`placeTalk`), and the one it is in. Declared up here because
/// `autoGrow` places it and runs from the first thread that opens.
const talkSlots = {
  hint: inputShellEl.querySelector('.talk-slot[data-slot="hint"]'),
  row: inputShellEl.querySelector('.talk-slot[data-slot="row"]'),
  voice: inputShellEl.querySelector('.talk-slot[data-slot="voice"]'),
};
let talkPlace = "row";
const inputEl = el("input");
/// **WHILE A REPORT IS OPEN IN THE RICH PANEL, NOTHING MOVES FOCUS TO THE CONVERSATION'S
/// MESSAGE BOX** (nightly 49's walk, D28). The conversation behind the panel keeps working:
/// on 13aa9bc0f the first-run "Not now" finishing (`declineFirstRunInterview`) called
/// `inputEl.focus()` while the user was typing their answer in the panel, so the next words and
/// Return went to Rich as a conversation message. Every app call that focuses this box goes
/// through this one method, whichever file makes it (`main.js`, `home.js`, `questions.js`,
/// other UI modules reach it as `#input`), so the rule is here and not in each caller. The user
/// can still click or Tab into the box: neither calls `focus()`. `bug-dock-open` is the panel's
/// own state (`bug-report.js` `showDock`/`hideDock`); once it closes, focus calls work again.
inputEl.focus = (function (focus) {
  return function (options) {
    if (document.body.classList.contains("bug-dock-open")) return;
    return focus.call(this, options);
  };
})(inputEl.focus);
const sendBtn = el("send");
const stopBtn = el("stop");
const talkToggleBtn = el("talk-toggle");
const talkIcon = talkToggleBtn.querySelector(".talk-icon");
/// Why voice is off, when RichOS knows why (nightly D3). Lives beside the composer rather
/// than in `#voice-panel`, because the panel only opens once he is IN voice mode and the
/// whole point of this line is the case where he cannot get there.
const voiceUnavailableEl = el("voice-unavailable");
const voicePanelEl = el("voice-panel");
const voiceListeningEl = el("voice-state-listening");
const voiceNoAudioEl = el("voice-state-no-audio");
const voiceSpeakingEl = el("voice-state-speaking");
const bargeInBtn = el("voice-barge-in");
const voiceRetryBtn = el("voice-retry");
const voiceNoAudioLabel = el("voice-no-audio-label");
const voiceInputsEl = el("voice-inputs");
const NO_AUDIO_LINE = voiceNoAudioLabel.textContent;
// Getting the speech model (2026-09-17). Four rows in the SAME panel — the CEO pressed  to
// talk, and answering "not yet" on a different screen answers a different question.
const voiceModelOfferEl = el("voice-state-model-offer");
const voiceModelOfferLabel = el("voice-model-offer-label");
const voiceModelGetBtn = el("voice-model-get");
const voiceModelProgressEl = el("voice-state-model-progress");
const voiceModelProgressLabel = el("voice-model-progress-label");
const voiceModelBar = el("voice-model-bar");
const voiceModelStopBtn = el("voice-model-stop");
const voiceModelFailedEl = el("voice-state-model-failed");
const voiceModelFailedLabel = el("voice-model-failed-label");
const voiceModelRetryBtn = el("voice-model-retry");
const voiceModelInstalledEl = el("voice-state-model-installed");
const voiceModelListenBtn = el("voice-model-listen");
const slideoverEl = el("slideover");
const slideoverBackdrop = el("slideover-backdrop");
const slideoverBody = el("slideover-body");
const jumpLatestBtn = el("jump-latest");
const liveRegionEl = el("live-region");
const drillChipEl = el("drill-chip-zone");
// Round 27: what the rail gear's Preferences held, as parts of the one Settings panel.
const settingsPartsEl = el("settings-parts");

// ---------------------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------------------
// NAVIGATION STATE (UX §3). `navTree` is the shape `navigation_tree` returns: entity
// groups whose threads were already placed by the ledger's immutable binding, plus a
// separate `unbound` list. The renderer NEVER re-buckets threads by entity id — that
// decision belongs to the authority that owns the binding, not to this file.
let navTree = { groups: [], unbound: [], active: null, unbound_explanation: "" };
// The AUTHORITATIVE scope, straight from `active_context` (person+entity+thread+revision).
// The header renders from this and not from `activeThreadId`, so a renderer bug can show
// the wrong thread but can never mislabel which entity the CEO is talking to.
let activeContext = null;
let navPrefs = null; // durable rail prefs (nav.rs): width, collapsed sets, pins, renames
/// WHICH COMPANY THIS COPY OF RICH WORKS FOR — the shape `entity_choice` returns.
/// `chosen: null` is the state that makes the app ask, and it is the ONLY signal the boot
/// path needs. `null` here (rather than an object with a null `chosen`) means the command
/// itself did not answer, which is the browser preview and is treated as "not asking".
let entityChoice = null;

// ---------------------------------------------------------------------------------------
// WHO IS ALLOWED TO DECIDE WHICH THREAD IS ON SCREEN
// ---------------------------------------------------------------------------------------
//
// THE RAIL IS PRESSABLE BEFORE `init()` HAS FINISHED, AND THAT IS CORRECT. `refreshNavigation()`
// paints real `.nav-thread` buttons wired to real handlers, and from that instant pressing one
// does exactly what it says. What was NOT correct is what came after: `init()` made five more
// bridge calls and then opened the thread the LAST session had ended on, over the top of the
// one the CEO had just asked for, with no error and no sign that anything had been refused.
//
// MEASURED 2026-09-06 on this file at `041eee8`, WebKit, mock bridge, one uniform latency per
// bridge call. `init()` reaches the rail on its 7th call and its landing branch 5 calls later;
// a press is overwritten when its own two-call chain (`switch_thread`, `active_context`) cannot
// land before that branch — i.e. between 3 and 5 call-times after the row appears:
//
//     lag    predicted wrong window     measured wrong (click N ms after the row exists)
//     120ms  [3x120, 5x120) = 360-600   350, 400, 450, 500, 550     (ok at 300 and 600)
//     400ms  [3x400, 5x400) = 1200-2000 1200, 1600                  (ok at 800 and 2000)
//
// At 120 ms — an ordinary machine, not a pathological one — pressing "hiring" landed the CEO on
// "general": Harbor Analytics, "Running", zero turns, under a rail row he never pressed.
//
// THE FIX IS NOT A SHORTER WINDOW, IT IS NO WINDOW. Two counters, both taken synchronously, so
// no interleaving of the awaits can produce a different answer:
//
//   * `handNavigations` — a thread the CEO ASKED for. `init()`'s landing branch is a RESTORE of
//     where the last session ended, and a restore is lower authority than a live instruction:
//     if he has chosen, the restore does not run at all, so nothing is opened over his choice
//     and no `switch_thread` for the old thread is issued behind it either.
//   * `navTicket` — every `openThread` takes one before its first `await` and abandons itself
//     after every `await` if a newer one has started. This is what stops "whichever chain
//     finishes last wins", which is the same defect between two presses as it is between a
//     press and the boot.
//
// WHY HONOR THE PRESS RATHER THAN DISARM THE ROW UNTIL BOOT ENDS. A row that is painted, named,
// and carrying a handler which works is not a placeholder — disarming it would be a control that
// looks pressable and is not, which is the same family of defect one level along, and it would
// cost the CEO the fastest path into his own work on every launch. §21's rule is the argument
// as well: a REMEMBERED selection must never overwrite a CHOSEN one.
let openingThread = null;
// Bound models retain already rendered messages while activation waits for the writer.
// Each entry belongs to an immutable entity/thread pair. Keep this window cache bounded.
const threadViews = new Map();
let threadViewEpoch = 0;
function threadViewKey(entityId, threadId) { return JSON.stringify([entityId, threadId]); }
function rememberThreadView() {
  if (!timelineModel.entityId || !timelineModel.threadId || timelineModel.cacheEpoch !== threadViewEpoch) return;
  const key = threadViewKey(timelineModel.entityId, timelineModel.threadId);
  threadViews.delete(key);
  threadViews.set(key, { model: timelineModel, techy });
  while (threadViews.size > 12) threadViews.delete(threadViews.keys().next().value);
}
function updateCachedThread(method, payload) {
  const entry = threadViews.get(threadViewKey(payload.entityId, payload.threadId));
  if (entry && entry.model !== timelineModel) window.RichTimeline[method](entry.model, payload);
}
let navTicket = 0; // every openThread takes one, synchronously, before its first await
let handNavigations = 0; // how many threads the CEO has asked for himself this launch
let companyQuestionWaits = false; // the launch's company question, held while he is on a rail page

/// The backend's activation, ISSUED IN THE ORDER IT WAS ASKED FOR.
///
/// Two `switch_thread` invokes in flight at once can be applied by the Rust side in either
/// order, and the loser is what the next launch restores — so a race here does not end when the
/// window is repainted, it is remembered. Chaining them costs the second press one round trip
/// and buys an ordering that does not depend on how long either takes.
let switchChain = Promise.resolve();
let creatingChats = 0;
function switchThreadInOrder(threadId) {
  const args = creatingChats ? {threadId, duringCreation:true} : {threadId};
  const activate = () => Bridge.invoke("switch_thread", args);
  const next = switchChain.then(activate, activate);
  switchChain = next.then(
    () => {},
    () => {}
  );
  return next;
}

let mainView = "conversation"; // "conversation" | "entity" | "unbound"
let viewEntityId = null; // the entity whose overview / new-thread screen is showing
let draftEntityId = null; // §3.3: a draft thread bound to this entity, with NO record yet
/// Which of the entity screen's two faces is showing: "new" (a new chat, drawn in the rail as
/// a "New chat" row at the top of its company, round 32) or "overview".
let viewEntityMode = null;
/// Round 32's two arrivals, each a one-time light: a company just added, and a "New chat" row
/// just started. `{ id, at }`; the rail is rebuilt often, so a rebuild mid-animation carries
/// the elapsed time forward as a negative delay instead of replaying it from the start.
let arrivedCompany = null;
let arrivedDraft = null;
/// A chat just renamed by hand (round 35), `{ id, at }`: its row catches the same kind of light.
let renamedThread = null;
const RENAME_ARRIVAL_MS = 1600;
/// The rename open in a chat's row, `{ row, wrap, li, box, input, note, before }`, or null.
let renaming = null;
/// Whether a rebuild of the rail or the overview's rows was held back while that rename was open
/// (`renderRail`, `renderEntityRows`).
let railStaleWhileRenaming = false;
/// The rail control `#rail-tip` is showing its words for (round 32), or null.
let railTipFor = null;
let sendBlockedReason = null; // §21: non-null means send is refused, with this reason
/// What the composer says when NOTHING is running (§9.1). Held as state because §9.2
/// replaces it with "Add context or steer Rich…" while Rich works, and the idle text is
/// view-dependent ("Talk to Rich about a named company…" on an entity overview) — so it has to be
/// restored, not re-derived.
let idlePlaceholder = "Talk to Rich…";
const drafts = new Map(); // threadId -> unsent composer text (§3.1)
// The existing draft text plus numeric authorship around generated attachment context.
const authoredDrafts = new Map();
// Unfinished speech lives only in this app session. Until the first
// edit, park just the draft that was in the box before it arrived.
const beforeSpeech = new Map();
const utf8Length = (text) => window.RichAuthored.length(text);
let draftBeforeInput = null;
function draftAuthorshipKey() {
  return draftEntityId ? ENTITY_DRAFT_PREFIX + draftEntityId : activeThreadId;
}
function authoredDraftCapture(key, text) {
  return window.RichAuthored.forSend(authoredDrafts.get(key), text);
}
function rememberAuthoredDraft(key, text, capture) {
  authoredDrafts.set(key, { text, ranges: window.RichAuthored.ranges(text, capture) });
}
function editDraftAuthorship() {
  const key = draftAuthorshipKey(), before = draftBeforeInput;
  draftBeforeInput = null;
  let saved = authoredDrafts.get(key);
  if (!saved) return;
  if (before && before.key === key && before.text !== saved.text) saved = { text: before.text, ranges: [[0, utf8Length(before.text)]] };
  const hint = before && before.key === key && before.text === saved.text ? {
    start: utf8Length(before.text.slice(0, before.start)), end: utf8Length(before.text.slice(0, before.end))
  } : null;
  const next = window.RichAuthored.edit(saved, inputEl.value, hint);
  if (window.RichAuthored.capture(next.text, next.ranges).authoredBytes === utf8Length(next.text)) authoredDrafts.delete(key);
  else authoredDrafts.set(key, next);
}

const scrollTops = new Map(); // threadId -> conversation scrollTop (§3.1)

// ---- and they survive a crash, which they did not until 2026-08-31 ----------------------
//
// THE GAP THIS CLOSES. The CEO's ruling on the splash carried a second requirement in its
// own right: "a crash-restart returns the user to exactly where they were." Most of that
// already worked and is guarded by `app/ui/tests/restart-scope.js` — the turn ledger knows
// an in-flight turn is unknown rather than finished, a mid-turn crash draws his prompt
// exactly once, the durable snapshot recovers missed stream events. But the two maps above
// were `new Map()` and nothing else. A half-written sentence in the composer, and the place
// in the conversation he had scrolled back to, survived a THREAD SWITCH and died with the
// process. That is the difference between "restart" and "crash-restart specifically", and
// it is the part he would actually notice.
//
// WRITTEN CONTINUOUSLY, NEVER ON THE WAY OUT. A crash is precisely the case where no exit
// handler runs, so `beforeunload` would save exactly the sessions that do not need saving.
// Every write below is debounced by `PARK_DEBOUNCE_MS` and happens while he types.
//
// LOCAL — this window's own origin, on
// his own disk, read by nothing else. `launch_no_outbound_tests.rs` covers this file.
//
// THE ENTITY BOUNDARY IS PRESERVED VERBATIM. `stashThreadViewState`'s comment explains why
// a draft may never follow him out of its entity: one Enter files the CEO's words in the
// wrong company. Persisting the maps changes nothing about that — the keys are unchanged,
// so a restored draft lands in exactly the thread it was written to and nowhere else.
const KEY_DRAFTS = "richos.view.drafts";
const KEY_SCROLL = "richos.view.scroll";

/// How long to wait after a keystroke before parking the draft. Long enough that a fast
/// typist is not writing to disk on every character, short enough that the most a crash can
/// cost him is the last few words rather than the paragraph.
const PARK_DEBOUNCE_MS = 400;

/// A ceiling on what is kept, so a pasted document cannot fill the origin's storage quota
/// and take every other local preference down with it. Drafts are parked newest-first and the
/// overflow is dropped; the ACTIVE thread's draft is written first, so the one he is
/// looking at is the one that is never the casualty.
const PARKED_DRAFT_MAX_CHARS = 64 * 1024;

function readJsonLocal(key) {
  try {
    const raw = window.localStorage.getItem(key);
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : null;
  } catch (_e) {
    // Storage denied, or a value some other version wrote. Either way the app opens with
    // empty maps, which is exactly today's behaviour and never a broken composer.
    return null;
  }
}

function writeJsonLocal(key, value) {
  try {
    window.localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch (_e) {
    return false;
  }
}

/// Refill the maps from the last run. Called once, at parse time, so the first `openThread`
/// of the launch already has them.
function loadParkedViewState() {
  const savedDrafts = readJsonLocal(KEY_DRAFTS);
  if (savedDrafts) {
    for (const [key, text] of Object.entries(savedDrafts)) {
      if (typeof text === "string" && text) drafts.set(key, text);
    }
    for (const [key, bytes] of Object.entries(savedDrafts.__authoredPrefixBytes || {})) {
      const text = savedDrafts[key];
      if (typeof text === "string" && Number.isInteger(bytes) && bytes >= 0 && bytes <= utf8Length(text)) {
        rememberAuthoredDraft(key, text, { authoredBytes: bytes });
      }
    }
    for (const [key, ranges] of Object.entries(savedDrafts.__authoredRanges || {})) {
      const text = savedDrafts[key];
      if (typeof text === "string") authoredDrafts.set(key, { text, ranges: window.RichAuthored.normalized(text, ranges) });
    }
  }
  const savedScroll = readJsonLocal(KEY_SCROLL);
  if (savedScroll) {
    for (const [key, top] of Object.entries(savedScroll)) {
      if (typeof top === "number" && isFinite(top) && top >= 0) scrollTops.set(key, top);
    }
  }
}

let parkTimer = null;

/// Write both maps out. The ACTIVE thread's live composer text is folded in first, because
/// `drafts` only receives it when he navigates away and a crash is not a navigation.
function parkViewStateNow() {
  const out = {};
  let budget = PARKED_DRAFT_MAX_CHARS;
  const put = (key, text) => {
    if (beforeSpeech.has(key)) text = beforeSpeech.get(key).text;
    if (!key || typeof text !== "string" || !text) return;
    if (text.length > budget) return;
    budget -= text.length;
    out[key] = text;
  };
  if ((mainView === "conversation" || mainView === "opening") && activeThreadId) put(activeThreadId, inputEl.value);
  else if (mainView === "entity" && viewEntityId) put(ENTITY_DRAFT_PREFIX + viewEntityId, inputEl.value);
  for (const [key, text] of drafts) if (!(key in out)) put(key, text);
  const authoredRanges = {};
  for (const [key, saved] of authoredDrafts) if (out[key] === saved.text) authoredRanges[key] = saved.ranges;
  for (const [key, original] of beforeSpeech) {
    if (original.saved && out[key] === original.saved.text) authoredRanges[key] = original.saved.ranges;
  }
  if (Object.keys(authoredRanges).length) out.__authoredRanges = authoredRanges;
  writeJsonLocal(KEY_DRAFTS, out);

  rememberScrollPosition();
  writeJsonLocal(KEY_SCROLL, Object.fromEntries(scrollTops));
}

/// Park soon. Every caller uses this rather than `parkViewStateNow`, so no path can turn
/// typing into a write per character.
function parkViewStateSoon() {
  if (parkTimer !== null) return;
  parkTimer = setTimeout(() => {
    parkTimer = null;
    parkViewStateNow();
  }, PARK_DEBOUNCE_MS);
}

loadParkedViewState();
// threadId -> "working" | "unseen" | "failed". LIVE, per-thread, and only ever written
// from a positive `rich://` event — never inferred from silence, never from a timer.
const liveStatus = new Map();
// threadId -> "working" | "unseen" | "failed" for the RAIL only (see the live-status block
// at the bottom of this file). The conversation's own live state moved to the typed timeline
// model in `timeline.js` — one model, fed by the seven §13 events and the `get_timeline`
// snapshot, with `sessionLiveTurns` carrying what is running in threads that are not on
// screen.
let activeThreadId = null;
/// Sends pressed before launch or New chat has a thread, in the order he pressed
/// them, each with its own bubble, authorship and files. Sent by `openThread` as it starts
/// opening one (`send()`'s launch hold). Empty when none waits.
let launchSendsHeld = [];
let launchCreating = null;
let draftActivationRevision = 0;
let launchNeedsCompany = false;
// One finite status for the private Bust a bug screen snapshot. No message,
// file, company or conversation identifiers.
let launchSendStatus = null;
const LAUNCH_TRAY = "launch:composer";
/// **HELD SENDS GO TO RICH IN LINE, one after another.** Tauri runs every command as its own task
/// on a multi-threaded runtime (`crates/richos-command/src/lib.rs`), so two `send_message` calls
/// issued together race each other to the intake log, and nightly 69 lost that race: the
/// correction pressed second became intake 1 (esc-20261020T225934Z-0d59dda7). So a held send,
/// and any send pressed while one is still in line, goes out only after the one ahead of it has
/// been accepted: its thread's `turn-status: queued` arrived, or its call ended. `sendLine` is the
/// last send in line until then, null when the line is empty (so an ordinary send never waits);
/// `sendWaitingForAcceptance` is the one call in flight, `{ threadId, leave }`.
let sendLine = null;
let sendWaitingForAcceptance = null;
/// The initial lookup is done. A picker or thread creation can still be outstanding.
let launchLanded = false;
let voiceMode = false;
let voiceOpening = null;
let voiceStopping = null;
let voiceCapture = { open: false, revision: -1 };
/// **CAN THIS MACHINE TURN SPEECH INTO WORDS?** Read once at launch from `voice_readiness`.
///
/// FALSE UNTIL PROVEN, and the direction is the whole point. A command that is missing, a
/// backend that errors, a preview that does not implement it — every unknown resolves to
/// "do not offer voice", because the failure this exists to prevent is an affordance that
/// is offered and cannot work. The opposite failure (voice quietly unoffered on a machine
/// that could have run it) costs a feature nobody was promised.
let voiceAvailable = false;
/// WHICH gap this machine has: "ready" | "toolchain-missing" | "model-missing" | "refused".
///
/// A SECOND VARIABLE RATHER THAN A WIDENED `voiceAvailable`, because the two answer different
/// questions and one of them must not drift. `voiceAvailable` means "speech can happen RIGHT
/// NOW" and decides the greeting's voice invitation; this one means "what is in the way", and
/// decides whether the panel opens on an offer instead of a microphone.
let voiceState = "toolchain-missing";
/// What RichOS would download, from `voice_readiness`. `null` whenever there is nothing it can
/// do — and its absence is the instruction, never a reason to render a disabled button.
let voiceModelOffer = null;
/// Is a model download running right now? Set from `rich://voice-model`, never from a timer and
/// never inferred from the absence of an event.
let voiceModelBusy = false;
let savedWork = {items: [], omitted: 0};
/// The background ASSIGNMENTS on this conversation — what he asked for, and what each one
/// is doing right now. Separate from `savedWork`, which is the engine's receipts for what a
/// worker did (background-work spec §1: the register exists from the moment he speaks,
/// before any workspace does).
let assignments = {rows: []};
let workStatusRead = 0;
let workStatusBusy = false;
let drillItems = []; // populated from the real `get_worker_status` command — honest-empty
// until the engine has ever completed a task since boot (richos-core's worker_status.rs).
// The view's OWN authoritative counts (§7.3). Never re-derived from `drillItems`, and
// `needs_you` is deliberately absent: it is structurally 0 and there is no signal for it.
let workerCounts = { active: 0, livenessUnknown: 0 };
let quotaActivity = { held: [], released: [] };

// COMPANY IDENTITY — the rail header per the UX direction §2.1 is "the company/CEO identity, not
// RichOS." Backed by `get_company_name` (main.rs, wired in init() below). This constant
// is now ONLY the client-side safety fallback if that invoke ever fails/rejects (e.g. the
// mock harness, which doesn't wire this command) — richos-core's config.rs carries the
// real, matching default ("My Company") for the live Tauri path, so the two can't drift.
const COMPANY_LABEL_FALLBACK = "My Company";

// ---------------------------------------------------------------------------------------
// Formatting helpers
// ---------------------------------------------------------------------------------------
function formatTime(ms) {
  return new Date(ms).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
}

function timeGapMinutes(aMs, bMs) {
  return Math.abs(aMs - bMs) / 60000;
}

// ---------------------------------------------------------------------------------------
// LEFT NAVIGATION (UX §3)
//
// The rail is a stable hierarchy — entity areas, then their threads — not a flat list of
// every conversation (§3.1). Two rules shape everything below:
//
//   1. GROUPING IS NOT DONE HERE. `navigation_tree` (src-tauri/src/main.rs) returns threads
//      already inside their entity's group, resolved through `Ledger::thread_binding` — the
//      accessor that reads the immutable durable record. This file renders the groups it is
//      given. It never sorts a flat list into buckets by an entity id, because an entity is
//      a privacy boundary (§1) and a bucketing bug here would be a boundary violation with
//      nothing to catch it.
//
// Status comes from the same locally saved turns, assignments, questions and quota holds
// as the conversation. Turn-start events also cover the gap before the next read.
// ---------------------------------------------------------------------------------------

function allRows() {
  const rows = [];
  for (const g of navTree.groups) for (const t of g.threads) rows.push(t);
  for (const t of navTree.unbound) rows.push(t);
  return rows;
}

function threadRow(threadId) {
  return allRows().find((t) => t.id === threadId) || null;
}

function entityOf(entityId) {
  const g = navTree.groups.find((g) => g.entity.id === entityId);
  return g ? g.entity : null;
}

function entityLabel(entityId) {
  const e = entityOf(entityId);
  return e ? e.display_name : "No entity";
}

function statusFor(row) {
  return window.RichChatList.status(row, openQuestionCounts[row.id] || 0, liveStatus.get(row.id));
}

function isCollapsed(entityId) {
  return !!(navPrefs && navPrefs.collapsed_entities.includes(entityId));
}

let openQuestionCounts = {};
async function refreshQuestionCounts() {
  if (allRows().some((row) => row.chat)) return;
  try { openQuestionCounts = await Bridge.invoke("open_question_counts") || {}; renderRail(); } catch (_) {}
}
document.addEventListener("richos-questions-changed", refreshQuestionCounts);
window.addEventListener("DOMContentLoaded", refreshQuestionCounts);

// WebKit needs the original control through mouseup and click (or Space
// keyup). A sibling can move the target too, so hold layout-changing
// paints across the document. Coalesce by paint region, never replay input.
let lastRedrawPress = "";
const deferWhilePressed = (() => {
  let press;
  const pending = new Map();
  function begin(event) {
    // A card can own a click on its padding or a non-button child.
    // Backdrops only act on direct hits. Never include a whole dialog
    // (or its scrollable contents) when the user selects text inside.
    const target = event.target.closest?.("button, label, input, select, textarea, a, summary, [role=button], [role=option], [role=listitem][tabindex], [role=menuitem], [role=tab], [role=switch], [contenteditable=true], .tl-rfile, .yf-item, .ef-steps, #bp-calendar-row, #cx-name, #home-door-cap, #home-overlay")
      || (event.target.matches?.(".overlay, #rom-card, #res-card, [id$='-scrim'], .home-prefs-scrim, .efw-scrim, .rf-folders-scrim, #slideover-backdrop") ? event.target : null);
    press = { id: event.pointerId, target };
  }
  function release(event) {
    if (!press || press.ending || (event.type !== "blur" && event.pointerId !== press.id)) return;
    const ending = press;
    ending.ending = true;
    // A microtask at pointerup can still run before the native click.
    setTimeout(() => {
      if (ending.surface) {
        lastRedrawPress = ending.surface + (ending.clicked ? ", click observed" : ", no matching click observed");
      }
      if (press && press !== ending) return;
      press = null;
      const paints = [...pending.values()];
      pending.clear();
      for (const paint of paints) paint();
    }, 0);
  }
  window.addEventListener("pointerdown", event => { if (event.isPrimary) begin(event); }, true);
  window.addEventListener("keydown", event => {
    if (event.key === " " && !event.repeat && event.target.matches?.("button, [role=button]")) begin(event);
  }, true);
  window.addEventListener("click", event => {
    // The target is settled. Let the click's own handler paint immediately.
    if (!event.isTrusted || !press?.ending) return;
    press.clicked = press.target?.contains(event.target);
    press = null;
  }, true);
  window.addEventListener("pointerup", release, true);
  window.addEventListener("pointercancel", release, true);
  window.addEventListener("keyup", event => { if (event.key === " ") release(event); }, true);
  window.addEventListener("blur", release);
  window.addEventListener("pointermove", event => {
    if (press && !event.buttons) release(event);
  }, true);
  // Independent updates on one surface can supply their own stable key.
  return (region, paint, key = region) => {
    if (!press?.target || !region?.isConnected) return false;
    // One finite outcome for Bust a bug. No element text, paths or IDs.
    if (!press.surface || region.contains(press.target)) {
      press.surface = region === railNavEl ? "sidebar" : region === messagesEl ? "conversation"
        : region.id === "op-body" ? "output" : region.id === "set-menu" ? "settings" : "other control";
    }
    pending.set(key, paint);
    return true;
  };
})();

// Only for lists with a fixed control layout per key. A retained listener
// must depend on the key alone. Each list has its own keys: the same chat
// can occur in Needs you, its company and the overview at the same time.
function reconcileRows(parent, rows, key, repaint) {
  if (deferWhilePressed(parent, repaint)) return;
  const previous = new Map(Array.from(parent.children, child => [key(child), child]));
  const next = rows.map(row => {
    const id = key(row);
    const old = previous.get(id);
    if (!old) return row;
    previous.delete(id);
    patchRow(old, row, repaint);
    return old;
  });
  if (next.length === parent.children.length && next.every((row, i) => row === parent.children[i])) return;
  const focused = document.activeElement;
  for (const removed of previous.values()) removed.remove();
  let cursor = parent.firstChild;
  for (const row of next) {
    if (row === cursor) cursor = cursor.nextSibling;
    else parent.insertBefore(row, cursor);
  }
  if (focused !== document.activeElement && parent.contains(focused)) focused.focus({ preventScroll: true });
}

function patchRow(current, fresh, repaint) {
  if (current.isEqualNode(fresh)) return;
  for (const name of current.getAttributeNames()) {
    if (!fresh.hasAttribute(name) && name !== "aria-describedby") current.removeAttribute(name);
  }
  for (const { name, value } of fresh.attributes) {
    if (name === "style" && current.style.getPropertyValue("--arrival-delay") && fresh.style.getPropertyValue("--arrival-delay")) continue;
    if (current.getAttribute(name) !== value) current.setAttribute(name, value);
  }
  if (fresh.classList.contains("nav-threads")) {
    reconcileRows(current, [...fresh.children], chatRowKey, repaint);
    return;
  }
  // The fixed parts include the spans and SVG paths under the pointer.
  // Replacing even those can cost a click in WebKit.
  let child = current.firstChild;
  for (const part of [...fresh.childNodes]) {
    if (!child) {
      current.appendChild(part);
      continue;
    }
    const next = child.nextSibling;
    if (child.nodeName !== part.nodeName) child.replaceWith(part);
    else if (part.nodeType === Node.TEXT_NODE) {
      if (child.data !== part.data) child.data = part.data;
    } else patchRow(child, part, repaint);
    child = next;
  }
  while (child) {
    const next = child.nextSibling;
    child.remove();
    child = next;
  }
}

window.RichRedraw = {
  defer: deferWhilePressed,
  rows: reconcileRows,
  lastDeferredPress: () => lastRedrawPress,
};

function chatRowKey(item) {
  const id = item.querySelector("[data-thread-id]")?.dataset.threadId;
  if (id) return "thread:" + id;
  return item.dataset.callKey || item.className; // call, draft or empty row
}

function buildThreadRow(row, opts) {
  opts = opts || {};
  const li = document.createElement("li");
  li.className = "nav-thread-item";

  // The chat on screen is marked; on a company's own screen (its overview, or a new chat in it)
  // no existing chat is on screen, so none is (round 32: the "New chat" row takes the mark).
  const onScreen = row.id === activeThreadId && mainView !== "entity";
  const wrap = document.createElement("div");
  wrap.className = "nav-thread-row" + (onScreen ? " is-active" : "");
  // A chat just renamed by hand catches the gold light once (round 35), across rebuilds.
  carryArrival(wrap, renamedThread, row.id, RENAME_ARRIVAL_MS, "is-renamed");

  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = "nav-thread";
  btn.dataset.threadId = row.id;

  const title = document.createElement("span");
  title.className = "nav-thread-title";
  title.textContent = row.display_title;
  btn.appendChild(title);

  // The accessible name carries entity, state and (in the Pinned group) which entity the
  // thread lives in — §18: "worker chips: buttons with name, role and state in accessible
  // label", and the same standard applies to a thread row.
  const parts = [row.display_title];
  window.RichChatList.dressRow(row, opts, wrap, btn, parts, entityLabel(row.entity_id), statusFor(row));
  if (row.archived) parts.push("archived");
  btn.setAttribute("aria-label", parts.join(", "));
  if (onScreen) btn.setAttribute("aria-current", "true");

  btn.addEventListener("click", () => openThread(row.id));
  wrap.appendChild(btn);

  const more = document.createElement("button");
  more.type = "button";
  more.className = "nav-thread-more";
  more.textContent = "⋯";
  more.setAttribute("aria-haspopup", "menu");
  more.setAttribute("aria-label", "Actions for " + row.display_title);
  more.addEventListener("click", (e) => {
    e.stopPropagation();
    openThreadMenu(threadRow(row.id), more);
  });
  wrap.appendChild(more);

  // A right-click anywhere on the row opens the same menu as ⋯, at the pointer, instead of
  // WebKit's own "Reload" / "Look Up" menu (CEO, nightly 54, right-click-in-left-bar.mov).
  wrap.addEventListener("contextmenu", (e) => {
    // While the row is a rename field, a right-click in it keeps the field's editing menu.
    if (wrap.classList.contains("is-renaming")) return;
    e.preventDefault();
    const fromKeyboard = e.clientX === 0 && e.clientY === 0;
    openThreadMenu(threadRow(row.id), more, fromKeyboard ? null : { x: e.clientX, y: e.clientY });
  });

  // Keyboard parity with the pointer affordance (§18: all functions work by keyboard).
  wrap.addEventListener("keydown", (e) => {
    if (wrap.classList.contains("is-renaming")) return;
    if (e.key === "ContextMenu" || (e.shiftKey && e.key === "F10")) {
      e.preventDefault();
      openThreadMenu(threadRow(row.id), more);
    }
  });

  li.appendChild(wrap);
  return li;
}

function buildGroupShell(id, label, opts) {
  opts = opts || {};
  const section = document.createElement("section");
  section.className = "nav-group";
  section.setAttribute("role", "group");

  const head = document.createElement("div");
  head.className = "nav-group-head";

  const listId = "nav-list-" + id;
  const collapsed = opts.collapsible ? isCollapsed(id) : false;

  if (opts.collapsible) {
    const disc = document.createElement("button");
    disc.type = "button";
    disc.className = "nav-disclosure" + (collapsed ? " is-collapsed" : "");
    disc.textContent = "▾";
    disc.setAttribute("aria-expanded", String(!collapsed));
    disc.setAttribute("aria-controls", listId);
    disc.setAttribute("aria-label", (collapsed ? "Expand " : "Collapse ") + label);
    disc.addEventListener("click", () => toggleEntityCollapsed(id));
    head.appendChild(disc);
  }

  // A list's heading, never a control: a company's heading is `buildCompanyShell`'s.
  const labelEl = document.createElement("span");
  labelEl.className = "nav-group-label";
  labelEl.id = "nav-label-" + id;
  labelEl.textContent = label;
  head.appendChild(labelEl);
  section.setAttribute("aria-labelledby", labelEl.id);

  if (typeof opts.count === "number") {
    const count = document.createElement("span");
    count.className = "nav-group-count";
    count.textContent = String(opts.count);
    count.setAttribute("aria-hidden", "true");
    head.appendChild(count);
  }

  section.appendChild(head);

  const list = document.createElement("ul");
  list.className = "nav-threads";
  list.id = listId;
  if (collapsed) list.hidden = true;
  section.appendChild(list);

  return { section, list };
}

/// Round 32's symbols (Lucide's folder-open, folder, folder-plus, plus, chevron-down and
/// chevron-left, ISC), as markup the rail and the "+ New chat or company" menu share.
const ICONS = {
  folderOpen:
    '<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>',
  folder:
    '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  folderPlus:
    '<path d="M12 10v6"/><path d="M9 13h6"/><path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  chevron: '<path d="m6 9 6 6 6-6"/>',
  back: '<path d="m15 18-6-6 6-6"/>',
};
const ICON_STROKE = { plus: "2.4", chevron: "2.2", back: "2.2" };

function icon(name, className) {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("fill", "none");
  svg.setAttribute("stroke", "currentColor");
  svg.setAttribute("stroke-width", ICON_STROKE[name] || "2");
  svg.setAttribute("stroke-linecap", "round");
  svg.setAttribute("stroke-linejoin", "round");
  svg.setAttribute("aria-hidden", "true");
  if (className) svg.setAttribute("class", className);
  svg.innerHTML = ICONS[name];
  return svg;
}

/// Start an arriving row at its elapsed time, including when it appears in another list.
function carryArrival(node, arrival, id, ms, cls = "is-new") {
  if (!arrival || arrival.id !== id) return;
  const elapsed = Date.now() - arrival.at;
  if (elapsed >= ms) return;
  node.classList.add(cls);
  node.style.setProperty("--arrival-delay", -elapsed + "ms");
}
const COMPANY_ARRIVAL_MS = 1900;
const DRAFT_ARRIVAL_MS = 500;

/// A COMPANY IS THE HEADING OF ITS OWN SECTION (round 32, CEO 2026-10-19): a gold open folder in
/// front of the name (closed when collapsed), the name in full ink at reading size, its chat
/// count, and on hover or focus two controls at its right: collapse, and the plus that starts a
/// new chat there (its "+ New chat" tooltip is `#rail-tip`). Its chats hang underneath, indented
/// to the name under a guide line. "Pinned", "Needs an entity" and "Archived" keep
/// `buildGroupShell`: they are lists, not companies.
function buildCompanyShell(entity, count) {
  const id = entity.id;
  const name = entity.display_name;
  const collapsed = isCollapsed(id);
  const section = document.createElement("section");
  section.className = "nav-group nav-group--entity" + (collapsed ? " is-collapsed" : "");
  section.setAttribute("role", "group");
  section.dataset.entity = id;
  carryArrival(section, arrivedCompany, id, COMPANY_ARRIVAL_MS);

  const head = document.createElement("div");
  head.className = "nav-group-head";

  const labelEl = document.createElement("button");
  labelEl.type = "button";
  labelEl.className = "nav-group-label is-selectable";
  labelEl.id = "nav-label-" + id;
  const folder = icon(collapsed ? "folder" : "folderOpen", "co-folder");
  folder.dataset.folder = collapsed ? "closed" : "open";
  labelEl.appendChild(folder);
  const nameEl = document.createElement("span");
  nameEl.className = "co-name";
  nameEl.textContent = name;
  labelEl.appendChild(nameEl);
  // §3.1: selecting an entity LABEL opens its overview. It must not change the current
  // thread's scope, so this only changes what the main pane shows — `active_context`
  // is untouched until a thread is opened or a new one is started.
  labelEl.addEventListener("click", () => showEntityView(id, "overview"));
  labelEl.setAttribute("aria-label", name + " overview");
  head.appendChild(labelEl);
  section.setAttribute("aria-labelledby", labelEl.id);

  const countEl = document.createElement("span");
  countEl.className = "nav-group-count";
  countEl.textContent = String(count);
  countEl.setAttribute("aria-hidden", "true");
  head.appendChild(countEl);

  const listId = "nav-list-" + id;
  const tools = document.createElement("span");
  tools.className = "co-tools";
  const fold = document.createElement("button");
  fold.type = "button";
  fold.className = "co-tool nav-collapse";
  fold.appendChild(icon("chevron"));
  fold.setAttribute("aria-expanded", String(!collapsed));
  fold.setAttribute("aria-controls", listId);
  fold.setAttribute("aria-label", (collapsed ? "Expand " : "Collapse ") + name);
  fold.dataset.tip = collapsed ? "Expand" : "Collapse";
  fold.dataset.tipPos = "above";
  fold.addEventListener("click", async () => {
    hideRailTip();
    await toggleEntityCollapsed(id);
    const again = railNavEl.querySelector('.nav-group--entity[data-entity="' + CSS.escape(id) + '"] .nav-collapse');
    if (again) again.focus({ preventScroll: true });
  });
  tools.appendChild(fold);
  const add = document.createElement("button");
  add.type = "button";
  add.className = "co-tool nav-group-add";
  add.dataset.tip = "+ New chat";
  add.appendChild(icon("plus"));
  add.setAttribute("aria-label", "New chat in " + name);
  add.addEventListener("click", () => {
    hideRailTip();
    startNewChatIn(id);
  });
  tools.appendChild(add);
  head.appendChild(tools);
  section.appendChild(head);

  const list = document.createElement("ul");
  list.className = "nav-threads";
  list.id = listId;
  if (collapsed) list.hidden = true;
  section.appendChild(list);
  return { section, list };
}

/// The row a new chat has in the rail before its first message: "New chat", a gold dot, at the
/// top of its company's section, marked as what is on screen. It is the draft `showEntityView`
/// opened (§3.3: no record exists until the first send), so it carries no actions menu; a click
/// puts him back in its composer. The first send replaces it with the chat itself.
function buildDraftRow(entityId) {
  const li = document.createElement("li");
  li.className = "nav-thread-item";
  const wrap = document.createElement("div");
  wrap.className = "nav-thread-row is-draft is-active";
  carryArrival(wrap, arrivedDraft, entityId, DRAFT_ARRIVAL_MS);
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = "nav-thread";
  btn.setAttribute("aria-current", "true");
  const title = document.createElement("span");
  title.className = "nav-thread-title";
  const dot = document.createElement("span");
  dot.className = "draft-dot";
  dot.setAttribute("aria-hidden", "true");
  title.appendChild(dot);
  title.appendChild(document.createTextNode("New chat"));
  btn.appendChild(title);
  btn.addEventListener("click", () => inputEl.focus());
  wrap.appendChild(btn);
  li.appendChild(wrap);
  return li;
}

/// A company row's chats in the rail: not pinned, archived or put off for later.
function companyRowThreads(group) {
  return group.threads.filter((t) => !t.archived && !t.pinned && !t.chat?.later_until);
}

/// The number beside a company in the rail, which the company question shows too: its row's
/// chats and the calls another company shares with it.
function companyRowCount(group) {
  return companyRowThreads(group).length + (window.RichCallFiling?.linkRows?.(group.entity.id) || []).length;
}

function buildEntityGroup(group) {
  const entity = group.entity;
  const visible = companyRowThreads(group);
  // Two of his companies in one call: the other company lists it, under the meeting's name
  // (round 146). The row holds none of the call's content, and counts as one of its rows.
  const links = window.RichCallFiling?.linkRows?.(entity.id) || [];
  const { section, list } = buildCompanyShell(entity, visible.length + links.length);

  if (mainView === "entity" && viewEntityMode === "new" && viewEntityId === entity.id) {
    list.appendChild(buildDraftRow(entity.id));
  }

  list.append(...links);
  for (const row of visible) list.appendChild(buildThreadRow(row));
  // Only when it truly has none: a company whose chats are all pinned or archived has chats.
  if (!list.children.length && !group.threads.length) {
    const empty = document.createElement("li");
    empty.className = "co-empty";
    empty.textContent = "No chats yet";
    list.appendChild(empty);
  }

  return section;
}

function buildPinnedGroup(rows) {
  const { section, list } = buildGroupShell("pinned", "Pinned", { count: rows.length });
  for (const row of rows) list.appendChild(buildThreadRow(row, { showEntity: true }));
  return section;
}

/// The pre-entity quarantine (slice 1's `ThreadEntity::Unbound`). Its own top-level group,
/// never folded into an entity: putting it under one would be exactly the guess slice 1
/// refused to make. The heading says what is wrong in the product's own vocabulary.
function buildUnboundGroup(rows) {
  const { section, list } = buildGroupShell("unbound", "Needs an entity", { count: rows.length });
  section.classList.add("nav-group--unbound");
  for (const row of rows) list.appendChild(buildThreadRow(row));
  return section;
}

function buildArchivedGroup(rows) {
  const { section, list } = buildGroupShell("archived", "Archived", {
    collapsible: true,
    count: rows.length,
  });
  section.classList.add("nav-group--archived");
  if (!isCollapsed("archived")) {
    for (const row of rows) list.appendChild(buildThreadRow(row, { showEntity: true }));
  }
  return section;
}

function buildChatShelf(id, title, rows, option) {
  const { section, list } = buildGroupShell(id, title, { count: rows.length });
  section.classList.add("nav-group--" + id);
  for (const row of rows) list.appendChild(buildThreadRow(row, { [option]: true }));
  return section;
}

function chatWait(row) {
  const chat = row.chat || {};
  switch (statusFor(row)?.key) {
    case "needs": return chat.waiting_since ?? row.last_activity;
    case "stopped": return chat.stopped_at ?? row.last_activity;
    default: return chat.back_at ?? row.last_activity;
  }
}

// The pending order is visible as soon as the company is dropped. Unranked companies
// (including newly registered ones) keep their registry order after the saved companies.
let pendingCompanyOrder = null;
let companyOrderWrites = Promise.resolve();

function sortCompanies(companies, idOf = (company) => company.id) {
  const order = pendingCompanyOrder ?? navPrefs?.company_order ?? [];
  const rank = new Map(order.map((id, index) => [id, index]));
  for (const group of navTree.groups) {
    if (!rank.has(group.entity.id)) rank.set(group.entity.id, rank.size);
  }
  const position = (company) => rank.get(idOf(company)) ?? rank.size;
  return [...companies].sort((a, b) => position(a) - position(b));
}
window.RichCompanyOrder = sortCompanies;

function orderedCompanyGroups() {
  return sortCompanies(navTree.groups, (group) => group.entity.id);
}

function refreshCompanyOrder() {
  renderRail();
  const syncRows = (container, end = null) => {
    const rows = [...container.querySelectorAll(":scope > [data-company]")];
    const ordered = sortCompanies(rows, (row) => row.dataset.company);
    if (ordered.every((row, index) => row === rows[index])) return;
    const focused = document.activeElement;
    for (const row of ordered) container.insertBefore(row, end);
    if (rows.includes(focused)) focused.focus();
  };
  if (!newChatMenuEl.hidden && !formInMenu()) syncRows(newChatMenuEl, newChatMenuEl.querySelector(".m-sep"));
  if (!entityPickerEl.hidden) syncRows(entityPickerListEl);
  if (searchState.open && searchState.navHits.length) renderSearchResults();
  refreshCompanySetting();
  window.dispatchEvent(new Event("richos:company-order-changed"));
}

function moveCompany(id, index) {
  const order = orderedCompanyGroups().map((group) => group.entity.id);
  const from = order.indexOf(id);
  if (from < 0 || index < 0 || index >= order.length || index === from) return false;
  order.splice(from, 1);
  order.splice(index, 0, id);
  pendingCompanyOrder = order;
  refreshCompanyOrder();
  companyOrderWrites = companyOrderWrites.then(async () => {
    const saved = await saveNavChange("set_company_order", { order });
    if (saved) navPrefs.company_order = order;
    if (pendingCompanyOrder === order) {
      pendingCompanyOrder = null;
      if (!saved) refreshCompanyOrder();
    }
  });
  return true;
}

const COMPANY_DRAG_THRESHOLD = 6;
const COMPANY_SCROLL_EDGE = 28;
let companyDrag = null;
let suppressCompanyClick = false;

function companyFromLabel(target) {
  return target instanceof Element
    ? target.closest(".nav-group--entity .nav-group-label")?.closest(".nav-group--entity")
    : null;
}

function markCompanyDrop(drag, marker, side) {
  if (drag.marker === marker && drag.side === side) return;
  if (drag.marker) drag.marker.classList.remove(drag.side);
  if (marker) marker.classList.add(side);
  drag.marker = marker;
  drag.side = side;
}

function updateCompanyDrop(drag) {
  const bounds = railNavEl.getBoundingClientRect();
  const inside = drag.x >= bounds.left && drag.x < bounds.right &&
    drag.y >= bounds.top && drag.y < bounds.bottom;
  drag.slot = -1;
  if (inside) {
    const next = drag.others.findIndex((group) => {
      const head = group.firstElementChild.getBoundingClientRect();
      return drag.y < head.top + head.height / 2;
    });
    drag.slot = next < 0 ? drag.others.length : next;
    if (drag.slot !== drag.from) {
      const marker = next < 0 ? drag.others.at(-1) : drag.others[next];
      markCompanyDrop(drag, marker, next < 0 ? "company-drop-after" : "company-drop-before");
    } else {
      markCompanyDrop(drag, null);
    }
  } else {
    markCompanyDrop(drag, null);
  }
  return inside ? bounds : null;
}

function scrollCompanyDrag(drag, bounds) {
  if (!bounds) return;
  const top = railNavEl.scrollTop;
  const max = railNavEl.scrollHeight - railNavEl.clientHeight;
  const delta = drag.y - bounds.top < COMPANY_SCROLL_EDGE ? -8
    : bounds.bottom - drag.y < COMPANY_SCROLL_EDGE ? 8 : 0;
  if ((delta < 0 && top > 0) || (delta > 0 && top < max)) {
    drag.frame = requestAnimationFrame(() => {
      railNavEl.scrollTop += delta;
      scrollCompanyDrag(drag, updateCompanyDrop(drag));
    });
  }
}

function finishCompanyDrag(event, drop = false) {
  const drag = companyDrag;
  if (!drag || (event?.pointerId != null && event.pointerId !== drag.pointerId)) return;
  if (drag.active && drop) {
    drag.x = event.clientX;
    drag.y = event.clientY;
    updateCompanyDrop(drag);
  }
  companyDrag = null;
  if (!drag.active) return;
  cancelAnimationFrame(drag.frame);
  markCompanyDrop(drag, null);
  railNavEl.classList.remove("is-company-dragging");
  if (railNavEl.hasPointerCapture(drag.pointerId)) railNavEl.releasePointerCapture(drag.pointerId);
  if (drop && drag.slot >= 0 && drag.slot !== drag.from) {
    // Anchor the drop to the companies shown during the gesture, even if one arrived mid-drag.
    const before = drag.others[drag.slot];
    const anchor = before ?? drag.others.at(-1);
    const index = orderedCompanyGroups().filter((group) => group.entity.id !== drag.id)
      .findIndex((group) => group.entity.id === anchor.dataset.entity);
    if (index >= 0 && moveCompany(drag.id, index + (before ? 0 : 1))) return;
  }
  if (drag.railStale) renderRail();
}

window.addEventListener("pointerdown", () => { suppressCompanyClick = false; }, true);
railNavEl.addEventListener("pointerdown", (event) => {
  const section = companyFromLabel(event.target);
  if (!section || !navPrefs || companyDrag || !event.isPrimary || event.button !== 0) return;
  const companies = [...railNavEl.querySelectorAll(".nav-group--entity")];
  if (companies.length < 2) return;
  companyDrag = {
    id: section.dataset.entity, pointerId: event.pointerId,
    x0: event.clientX, y0: event.clientY, frame: 0,
    from: companies.indexOf(section), others: companies.filter((group) => group !== section),
  };
});
window.addEventListener("pointermove", (event) => {
  const drag = companyDrag;
  if (!drag || drag.pointerId !== event.pointerId) return;
  if (!(event.buttons & 1)) { finishCompanyDrag(event); return; }
  if (!drag.active) {
    if (Math.hypot(event.clientX - drag.x0, event.clientY - drag.y0) < COMPANY_DRAG_THRESHOLD) return;
    drag.active = true;
    suppressCompanyClick = true;
    railNavEl.setPointerCapture(event.pointerId);
    railNavEl.classList.add("is-company-dragging");
    hideRailTip();
  }
  drag.x = event.clientX;
  drag.y = event.clientY;
  cancelAnimationFrame(drag.frame);
  scrollCompanyDrag(drag, updateCompanyDrop(drag));
});
window.addEventListener("pointerup", (event) => finishCompanyDrag(event, true));
window.addEventListener("pointercancel", finishCompanyDrag);
window.addEventListener("blur", finishCompanyDrag);
railNavEl.addEventListener("lostpointercapture", finishCompanyDrag);
window.addEventListener("click", (event) => {
  if (!suppressCompanyClick || !event.detail) return;
  suppressCompanyClick = false;
  event.preventDefault();
  event.stopImmediatePropagation();
}, true);
window.addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || !companyDrag?.active) return;
  finishCompanyDrag();
  event.preventDefault();
  event.stopImmediatePropagation();
}, true);

document.addEventListener("richos-call-filing-changed", () => {
  renderRail();
  // A shared call changes a company row's number; the open company question shows the same one.
  paintEntityPickerCounts();
});

// During a press only a plain, single-line Working mark can change now.
// A pinned company tag wraps, a technical detail adds a line and even a
// count badge can change height. Leave those to the queued full paint.
function paintInlineWorking() {
  const rows = new Map(allRows().map(row => [row.id, row]));
  for (const button of railNavEl.querySelectorAll(".nav-thread[data-thread-id]")) {
    if (button.matches(":active") || button.querySelector(".nav-thread-entity, .chat-list-sub, .chat-count")) continue;
    const row = rows.get(button.dataset.threadId);
    if (!row || row.archived || (row.chat?.technical && row.chat.detail)) continue;
    const mark = button.querySelector(".chat-mark");
    const state = statusFor(row);
    if (mark && !mark.classList.contains("chat-mark--working")) continue;
    if (state && state.key !== "working") continue;
    if (!!state === !!mark) continue;
    const fresh = buildThreadRow(row).querySelector(".nav-thread");
    if (state) button.append(fresh.querySelector(".chat-mark"));
    else mark.remove();
    button.title = fresh.title;
    button.setAttribute("aria-label", fresh.getAttribute("aria-label"));
  }
}

function renderRail() {
  // A rename open in the rail is not torn down under his typing by a turn event's rebuild; the
  // rebuild runs the moment the rename closes (`finishRename`).
  if (renaming && railNavEl.contains(renaming.wrap)) {
    railStaleWhileRenaming = true;
    return;
  }
  if (companyDrag?.active) {
    companyDrag.railStale = true;
    return;
  }
  if (deferWhilePressed(railNavEl, renderRail)) return paintInlineWorking();
  const sections = [];
  window.RichProfile.renderWork();

  const rows = allRows();
  const attention = rows.filter((row) => !row.archived && ["needs", "stopped", "back"].includes(statusFor(row)?.key))
    .sort((a, b) => chatWait(a) - chatWait(b));
  // A held call's company question waits here too (round 146): one row, "RichBrief · Which company?".
  const callRows = window.RichCallFiling?.needsRows?.() || [];
  if (attention.length || callRows.length) {
    const shelf = buildChatShelf("needs", "Needs you", attention, "needsList");
    const list = shelf.querySelector(".nav-threads");
    if (list) list.prepend(...callRows);
    const count = shelf.querySelector(".nav-group-count");
    if (count) count.textContent = String(attention.length + callRows.length);
    sections.push(shelf);
  }

  const pinned = rows.filter((t) => t.pinned && !t.archived && !t.chat?.later_until);
  if (pinned.length) sections.push(buildPinnedGroup(pinned));

  // Every registered entity gets a row, INCLUDING one with zero threads — §3.1's
  // structure sketch shows `Prospects` as a bare row, and §21's "Empty entity" state only
  // exists if an empty entity is reachable.
  for (const group of orderedCompanyGroups()) sections.push(buildEntityGroup(group));

  const unbound = navTree.unbound.filter((t) => !t.archived && !t.chat?.later_until);
  if (unbound.length) sections.push(buildUnboundGroup(unbound));

  const later = rows.filter((t) => !t.archived && t.chat?.later_until)
    .sort((a, b) => a.chat.later_until - b.chat.later_until);
  if (later.length) sections.push(buildChatShelf("later", "Later", later, "laterList"));
  const archived = rows.filter((t) => t.archived);
  if (archived.length) sections.push(buildArchivedGroup(archived));
  reconcileRows(railNavEl, sections, section => section.dataset.entity !== undefined
    ? "company:" + section.dataset.entity : section.getAttribute("aria-labelledby"), renderRail);
  keepRailTip();
}

// ---- view switching --------------------------------------------------------------------

// Send transitions only. No draft text, attachment names or timer crosses the bridge.
let preparedCompany = null;
let preparedState = null;
let draftDictation = false;
let draftChange = Promise.resolve();
function reportDraft(entityId, draft) {
  // An empty or left event must never overtake a pending first keystroke.
  draftChange = draftChange.then(() => Bridge.invoke("prepare_new_chat", { entityId, draft })).catch(() => {});
}
function syncDraftSpare(reselected = false) {
  const company = mainView === "entity" && viewEntityMode === "new" &&
    !document.body.classList.contains("home-open") && (!window.RichNavRail || window.RichNavRail.page === "chats")
    ? draftEntityId : null;
  if (preparedCompany && preparedCompany !== company) {
    reportDraft(preparedCompany, "left");
    preparedState = null;
    draftDictation = false;
  }
  preparedCompany = company;
  if (!company) return;
  const draft = inputEl.value || draftDictation || window.RichAttachments?.hasItems() ? "writing" : "empty";
  if (!reselected && draft === preparedState) return;
  preparedState = draft;
  reportDraft(company, draft);
}
new MutationObserver(() => syncDraftSpare()).observe(document.body, { attributes: true, attributeFilter: ["class"] });
Bridge.listen("rich://dictation", ({ payload }) => {
  if (typeof payload?.listening !== "boolean" || !preparedCompany) return;
  draftDictation = payload.listening && document.activeElement === inputEl;
  syncDraftSpare();
});

function setMainView(view) {
  mainView = view;
  syncDraftSpare(view === "entity");
  paintMeetingScope();
  if (view !== "opening") openingThread = null;
  conversationEl.hidden = view !== "conversation" && view !== "opening";
  entityViewEl.hidden = view !== "entity";
  unboundViewEl.hidden = view !== "unbound";
  // The waiting band is a conversation surface. It never sits over the entity screen or the
  // §21 unbound screen, where there is no turn on screen for it to describe.
  hideWaitBandOffConversation();
  window.RichChatList.paintBand(view === "conversation" ? threadRow(activeThreadId) : null);
  // The files on the composer belong to what it is writing TO, like its words.
  if (window.RichAttachments) window.RichAttachments.sync();
  // And the Output buttons belong to the conversation on screen: no thread, no button, and a
  // panel that was open closes with the conversation (output side-panel PRD §6.2, §6.7).
  syncOutputThread();
  if (view !== "conversation" && view !== "opening") window.RichProfile.close({ instant: true, keepFocus: true });
}

/// The thread whose output the two buttons count and the panel lists: the conversation on
/// screen (or the one opening), and nothing on the company overview or the unbound screen.
function syncOutputThread() {
  if (!window.RichOutput) return;
  const showing = (mainView === "conversation" || mainView === "opening") && activeThreadId;
  window.RichOutput.setThread(showing ? activeThreadId : null);
}

function showConversationView() {
  viewEntityId = null;
  draftEntityId = null;
  sendBlockedReason = null;
  composerBlockedEl.hidden = true;
  composerScopeEl.hidden = true;
  inputEl.disabled = false;
  idlePlaceholder = "Talk to Rich…";
  inputEl.placeholder = idlePlaceholder;
  sendBtn.disabled = false;
  setMainView("conversation");
  showVoiceDraftLine();
  syncComposerMode();
  renderScopeHeader();
}

/// §21 "Entity binding failure", and the first UI anyone has built for it. Calm, in Rich's
/// register, send blocked, no stack trace. The explanation shown is the CORE's own wording
/// (`LedgerError::UnboundThread`, surfaced verbatim through `navigation_tree`), so the
/// screen and the guard that produced it can never drift apart.
function showUnboundView(row, rawError) {
  if (row?.entity_id && row.id === activeThreadId) drafts.set(activeThreadId, inputEl.value);
  const title = row ? row.display_title : "This thread";
  el("unbound-view-title").textContent = title;
  el("unbound-view-body").textContent =
    "I can't open this one. It has no entity home: it predates entity scoping and I won't guess " +
    "which entity this work belongs to. Filing it under the wrong one would mix up two companies' " +
    "records and that's not a mistake worth risking to save you a question.";
  // WHO CHANGES THIS, AND WHAT HAPPENS NEXT. The old sentence ended at "Binding it is an
  // explicit operator decision and there is no control for it in the app yet" — true, and
  // useless to the man reading it: it named no party, offered no next step, and left him
  // on the one screen in the app with nothing to press. A state he cannot fix has to say
  // who can. "Operator" is not a word he uses, so it says who that is in his terms.
  el("unbound-view-detail").textContent =
    (navTree.unbound_explanation || rawError || "") +
    " Filing it under a company is a job for whoever set RichOS up. There is no control for" +
    " it in the app yet, so it will not sort itself out. Meanwhile the button above starts a" +
    " fresh thread wherever you say and I'll carry on there.";
  sendBlockedReason = "This thread has no entity home, so I can't take a message in it.";
  composerBlockedEl.textContent = sendBlockedReason;
  composerBlockedEl.hidden = false;
  composerScopeEl.hidden = true;
  inputEl.disabled = true;
  // The placeholder is part of the block: an inviting "Talk to Rich…" above a dead field
  // is the composer telling a small lie about what it will do.
  idlePlaceholder = "Send is off for this thread";
  inputEl.placeholder = idlePlaceholder;
  sendBtn.disabled = true;
  setMainView("unbound");
  syncComposerMode();
  renderScopeHeader();
}

/// §3.5 entity overview, and §21's empty-entity and new-thread screens — one surface with
/// three honest variants, because they differ only in how much there is to show.
function showEntityView(entityId, mode) {
  const entity = entityOf(entityId);
  if (!entity) return;
  companyQuestionWaits = false;
  // Only an explicit New chat (including a picker answer) can deliver here.
  // Opening a company from the rail or search is just a visit.
  const returningDraft = mode === "overview" && !launchCreating && launchSendsHeld.length > 0;
  if (mode === "new" && entityPickerCancel === cancelLaunchSends) entityPickerCancel = null;
  closeAnsweredThreadQuestion();
  leaveRailPage();
  if (launchCreating) parkLaunchDraft();
  if (returningDraft) cancelLaunchSends();
  if (mode === "new" && launchSendsHeld.length) {
    startLaunchChat(entityId, activeContext?.binding_revision ?? navTree.active?.binding_revision ?? 0);
    return;
  }
  // A company draft has no active thread. Stop exactly as on Stop talking
  // before displaying it, just as when switching to an existing chat.
  if (voiceMode || voiceOpening) exitVoiceMode();
  launchNeedsCompany = false;
  stashThreadViewState(ENTITY_DRAFT_PREFIX + entityId);
  // The old chat no longer owns the composer. Its ID must not reach the
  // first Send or the temporary conversation shown while creation waits.
  ++navTicket;
  draftActivationRevision = activeContext?.binding_revision ?? navTree.active?.binding_revision ?? 0;
  activeThreadId = null;
  activeContext = null;
  refreshTechy("");
  viewEntityId = entityId;
  viewEntityMode = mode;
  // A draft thread bound to this entity, with NO record persisted (§3.3). The record is
  // created on first send, inside `send()`.
  draftEntityId = entityId;
  sendBlockedReason = null;
  composerBlockedEl.hidden = !returningDraft;
  showVoiceDraftLine();
  inputEl.disabled = false;
  sendBtn.disabled = false;
  sendBtn.hidden = false;

  const group = navTree.groups.find((g) => g.entity.id === entityId);
  const threads = group ? group.threads.filter((t) => !t.archived && !t.chat?.later_until) : [];

  el("entity-view-name").textContent = entity.display_name;
  el("entity-view-line").textContent =
    threads.length === 0
      ? "Nothing here yet. I'll keep work for " + entity.display_name + " in this area."
      : "Everything I'm holding for " + entity.display_name + " lives here.";

  const facts = el("entity-view-facts");
  facts.innerHTML = "";
  const addFact = (k, v) => {
    const dt = document.createElement("dt");
    dt.textContent = k;
    const dd = document.createElement("dd");
    // `v` is free text in general ("3", a company name) but "Source root" is a filesystem
    // path — `wrapPathText` is a no-op break-opportunity insertion either way, so applying
    // it unconditionally costs nothing on the non-path facts.
    dd.appendChild(wrapPathText(v));
    facts.appendChild(dt);
    facts.appendChild(dd);
  };
  addFact("Chats", String(threads.length));
  if (entity.roots && entity.roots.length) addFact("Source root", entity.roots.join(", "));

  renderEntityRows();

  // §3.5 also lists "current priorities from ECS" and §3.1's entity overflow lists
  // "Edit entity". Neither is rendered: there is no ECS priorities source wired into this
  // app, and editing an entity after it exists is not built.
  //
  // THE SECOND HALF OF THIS NOTE WAS TRUE AND IS NOT ANY MORE. It read "the entity registry
  // is `EntityRegistry::dogfood()` — hard-coded on purpose so a missing or edited config
  // file cannot silently move a privacy boundary". That argument was reasoning about one
  // machine: on every other machine the hard-coded table published its author's company
  // list and left the app with no company the person could actually use. The registry is
  // his own file now (`docs/entity-registry.md`) and ADDING one is built — `register_entity`,
  // in the picker. What is still absent is EDITING one that exists, which is what this note
  // now says. Saying so is better than an empty panel that implies the data is merely
  // missing today.
  // NAMES THE PARTY. It used to read "Priorities and entity editing aren't wired yet —
  // this area is defined in code, not settings." Every clause is true and every clause is
  // addressed to an engineer: "wired", "defined in code" and "settings" all describe a
  // place the CEO cannot go, and no sentence said whose job it was, so the note read as a
  // thing he might be expected to fix. This is a NEEDS-SOMEONE-ELSE state and it now says
  // who, and that there is nothing here for him.
  el("entity-view-note").textContent =
    "I can't show priorities for this area yet and the area itself is set up inside RichOS " +
    "rather than in settings. Whoever set RichOS up is the one who changes it. Nothing here " +
    "needs you.";

  composerScopeEl.textContent =
    (mode === "new" ? "New chat in " : "Talk to Rich about ") + entity.display_name;
  composerScopeEl.hidden = false;
  idlePlaceholder = "Talk to Rich about " + entity.display_name + "…";
  inputEl.placeholder = idlePlaceholder;
  inputEl.value = drafts.get(ENTITY_DRAFT_PREFIX + entityId) || "";
  autoGrow();

  setMainView("entity");
  renderScopeHeader();
  renderRail();
  inputEl.focus();
}

/// The overview's chat rows, drawn from `navTree` as it is now. A rename open in one of them
/// is not torn down under his typing; the rows are drawn again when it closes (`finishRename`).
function renderEntityRows() {
  if (deferWhilePressed(entityViewEl, renderEntityRows)) return;
  const attentionList = el("entity-view-attention-list");
  const threadList = el("entity-view-thread-list");
  if (renaming && (attentionList.contains(renaming.wrap) || threadList.contains(renaming.wrap))) {
    railStaleWhileRenaming = true;
    return;
  }
  const group = navTree.groups.find((g) => g.entity.id === viewEntityId);
  const threads = group ? group.threads.filter((t) => !t.archived && !t.chat?.later_until) : [];

  // "Threads needing attention" — ONLY rows that carry a real mark. If nothing has a
  // signal, the block is absent rather than reassuringly empty.
  const attention = threads.filter((t) => statusFor(t));
  el("entity-view-attention").hidden = attention.length === 0;
  reconcileRows(attentionList, attention.map(row => buildThreadRow(row)), chatRowKey, renderEntityRows);

  el("entity-view-threads").hidden = threads.length === 0 || viewEntityMode === "new";
  reconcileRows(threadList, threads.map(row => buildThreadRow(row)), chatRowKey, renderEntityRows);
}

/// The sticky scope header (§4): the entity and thread every subsequent send runs under.
/// Read from `activeContext` (the binding) whenever one exists, so the header states what
/// the SPINE thinks the scope is rather than what this file believes it selected.
function renderScopeHeader() {
  if (deferWhilePressed(scopeEntityEl, renderScopeHeader)) return;
  paintMeetingScope();
  if (mainView === "opening" && openingThread) {
    const row = threadRow(openingThread.threadId);
    scopeEntityEl.textContent = row ? entityLabel(row.entity_id) : "";
    scopeSepEl.hidden = !row;
    scopeThreadEl.textContent = row ? row.display_title : "";
    return;
  }
  if (mainView === "entity" && viewEntityId) {
    scopeEntityEl.textContent = entityLabel(viewEntityId);
    scopeSepEl.hidden = false;
    scopeThreadEl.textContent = "New chat";
    return;
  }
  if (mainView === "unbound") {
    const row = threadRow(activeThreadId);
    scopeEntityEl.textContent = "No entity";
    scopeSepEl.hidden = false;
    scopeThreadEl.textContent = row ? row.display_title : "";
    return;
  }
  if (!activeContext) {
    scopeEntityEl.textContent = "";
    scopeSepEl.hidden = true;
    scopeThreadEl.textContent = "";
    return;
  }
  const row = threadRow(activeContext.thread_id);
  scopeEntityEl.textContent = entityLabel(activeContext.entity_id);
  scopeSepEl.hidden = false;
  scopeThreadEl.textContent = row ? row.display_title : "";
}

/// THE COMPANY HE IS IN, for a sheet that would otherwise ask (CEO feedback 2026-10-06, item
/// 2b: "I'm already in GPT Exporter, so this should already be selected"). The scope header's
/// own reading, in its order, then the company setting in force; `null` only when none of
/// them names one. The connected-folders sheet pre-selects it.
function companyOnScreen() {
  if (mainView === "opening" && openingThread) {
    const row = threadRow(openingThread.threadId);
    if (row && row.entity_id) return row.entity_id;
  }
  if (mainView === "entity" && viewEntityId) return viewEntityId;
  if (mainView !== "unbound" && activeContext && activeContext.entity_id) return activeContext.entity_id;
  return (entityChoice && entityChoice.chosen) || null;
}
window.RichCompanyOnScreen = companyOnScreen;

// ---- per-thread draft and scroll (§3.1) -------------------------------------------------

/// Park whatever is in the composer against the thing it was being written TO, then the
/// caller is free to load something else into it.
///
/// The entity case is not a nicety. An entity is a privacy boundary (§1), and leaving a
/// half-written sentence from one entity's thread sitting in another entity's composer
/// means one Enter files it in the wrong company. So the composer is emptied on every
/// move and only ever re-filled from the draft belonging to what is now on screen.
///
/// `destination` is the draft key of what is about to be on screen. WORDS TYPED BEFORE ANYTHING
/// WAS ON SCREEN TO OWN THEM go there (esc-20261020T171021Z-8fd0fca7). After a relaunch the
/// composer is typable while `init()` is still reading what to open (in the test guest, still
/// so 44 s after a relaunch), and no thread is active yet, so nothing above parked them: the
/// restore emptied the box and his first sentence was gone before he pressed Send. They were
/// addressed to no company, so they go to the first thing he lands on, after any draft it kept.
function stashThreadViewState(destination) {
  if (destination && !activeThreadId && mainView === "conversation" && window.RichAttachments) {
    window.RichAttachments.move(LAUNCH_TRAY, destination);
  }
  if ((mainView === "conversation" || mainView === "opening") && activeThreadId) {
    drafts.set(activeThreadId, inputEl.value);
  } else if (mainView === "entity" && viewEntityId) {
    drafts.set(ENTITY_DRAFT_PREFIX + viewEntityId, inputEl.value);
  } else if (destination && !activeThreadId && mainView === "conversation" && inputEl.value.trim()) {
    const kept = drafts.get(destination);
    drafts.set(destination, kept && kept.trim() ? kept + "\n\n" + inputEl.value : inputEl.value);
  }
  // Take the position before clearing the composer can resize the conversation.
  parkViewStateNow();
  inputEl.value = "";
  autoGrow();
}

/// Namespace for a draft that belongs to an ENTITY's new-thread composer rather than to a
/// thread. Prefixed so it can never collide with a thread id.
const ENTITY_DRAFT_PREFIX = "entity:";

/// A scroll position waiting for the DOM it belongs to. `{ threadId, top }`, or `top: null`
/// for "land at the newest turn". Consumed by `flushRender` — see below for why it cannot
/// be applied where it is set.
let pendingScrollRestore = null;
let pendingSearchAnchor = null;

function rememberScrollPosition() {
  // On the first send the temporary bubble has no thread yet, but the old ID
  // is still active. A rail page can also hide the pane before a delayed save.
  if (mainView !== "conversation" || !activeThreadId || timelineModel.threadId !== activeThreadId ||
      pendingScrollRestore?.threadId === activeThreadId || !conversationEl.clientHeight) return;
  // No saved offset means follow the newest answer, even if the window changes size.
  if (atBottom()) scrollTops.delete(activeThreadId);
  else scrollTops.set(activeThreadId, conversationEl.scrollTop);
}

function restoreThreadViewState(threadId) {
  inputEl.value = drafts.get(threadId) || "";
  autoGrow();
  const top = scrollTops.get(threadId);
  // §15: "preserve each thread's scroll position during thread switching". A thread that
  // has never been opened lands at the bottom — the newest turn.
  //
  // THE POSITION IS QUEUED, NOT APPLIED. This function runs at the end of `openThread`,
  // where `loadTimeline` has updated the MODEL but the render is still one animation frame
  // away (§15: "at most once per animation frame") — so the pane on screen is still the
  // PREVIOUS thread's DOM, at the previous thread's height. Writing the position here wrote
  // it against the wrong document twice over: the browser clamped it to the old content's
  // range, and then `flushRender`'s height anchor — which exists to hold content still when
  // something ABOVE it changes height — added the difference between the two threads'
  // heights on top.
  //
  // Measured before the fix, at 1200x420 with the seeded acme thread: parked at 0, restored
  // to 121; parked at 50, restored to 171; parked at 200, restored to 250 (the bottom).
  // A constant +121px = acme's scrollHeight minus the thread that was on screen when the
  // position was written. `app/ui/tests/restart-scope.js` is the check that fails on it.
  pendingScrollRestore = { threadId, top: typeof top === "number" ? top : null };
  followBottom = typeof top === "number" ? false : true;
  updateJumpButton();
}

// ---- opening a thread ------------------------------------------------------------------

/// `opts.restore` marks the ONE caller that is not the CEO asking: `init()`'s "put him back
/// where he was". See the block over `navTicket` — it yields to a press, and every other caller
/// counts as a press.
// A rail page (RichPass) replaces the conversation; every way into a chat or a company's new
// chat goes through openThread or showEntityView, so the page steps aside here, for the mouse
// and the keyboard alike, rather than in one handler per shortcut.
function leaveRailPage() {
  window.RichNavMore?.stepAside();
  const rail = window.RichNavRail;
  if (rail && rail.page !== "chats") rail.showPage("chats");
}

async function openThread(threadId, opts) {
  opts = opts || {};
  const row = threadRow(threadId);
  if (!row) return;
  if (!opts.restore) companyQuestionWaits = false;
  if (!opts.restore) leaveRailPage();
  // THE RESTORE NEVER OVERWRITES A CHOICE, and it is checked here as well as at the call site
  // so that a future second caller of the restore path inherits the rule rather than having to
  // remember it.
  if (opts.restore && !nothingChosen()) return;
  // Stop against the old chat before replacing the composer. Opening the
  // thread Talk just created is part of that same press.
  if ((activeThreadId || draftEntityId) && threadId !== activeThreadId && !opts.voiceDraft &&
      (voiceMode || voiceOpening)) exitVoiceMode();
  if (launchCreating) parkLaunchDraft();
  if (!row.entity_id && launchSendsHeld.length) cancelLaunchSends();
  launchNeedsCompany = false;
  // Counted BEFORE the "already there" return below: pressing the row you are on is still a
  // statement of where you want to be, and the restore has nothing to add to it.
  if (!opts.restore) handNavigations++;
  if (!opts.restore) closeAnsweredThreadQuestion();
  if (threadId === activeThreadId && mainView === "conversation" && !opts.reopen) {
    if (row.chat?.unread || row.chat?.back_at) {
      window.RichChatList.open(row, true);
      scheduleRender();
    }
    return;
  }

  // Taken before the first await. `stale()` is true from the instant a newer openThread has run
  // its own synchronous head, so an older chain resuming later paints nothing.
  const ticket = ++navTicket;
  const stale = () => ticket !== navTicket;

  if (mainView === "conversation") rememberThreadView();
  const cached = threadViews.get(threadViewKey(row.entity_id, threadId));
  const previousModel = openingThread ? openingThread.previousModel : timelineModel;
  stashThreadViewState(threadId);
  if (opts.voiceDraft) {
    // Talk created this thread for that composer. Nothing typed or attached
    // has been submitted. The new chat owns the draft from this point on.
    const key = ENTITY_DRAFT_PREFIX + opts.voiceDraft;
    drafts.set(threadId, drafts.get(key) || "");
    drafts.delete(key);
    if (authoredDrafts.has(key)) authoredDrafts.set(threadId, authoredDrafts.get(key));
    authoredDrafts.delete(key);
    window.RichAttachments?.move(key, threadId);
  }
  if (liveStatus.get(threadId) === "unseen") liveStatus.delete(threadId);
  window.RichChatList.open(row, !pendingSearchAnchor);
  activeThreadId = threadId;
  draftEntityId = null;
  savedWork = {items: [], omitted: 0};
  ++workStatusRead;
  // **AND THE OTHER TWO THINGS THE CHIP IS BUILT FROM, which were NOT being cleared.**
  // `renderDrillChip` reads exactly four pieces of state: `workerCounts`, `drillItems`,
  // `savedWork` and `assignments.rows`. Two of them were reset here and two were not, so
  // until the three-second poll below came back with this thread's answer the chip went on
  // printing the PREVIOUS conversation's counts — "2 working", "1 waiting for you",
  // "3 assignments running" — over the conversation he had just switched to. That is one
  // entity's work beside another entity's conversation, which is what the
  // `closeWorkerInspector()` call fourteen lines down calls "the exact shape of leak every
  // guard in this build exists to stop", and it was arriving through a different door.
  //
  // **WHAT THIS FIXES, AND WHERE THE OTHER HALF NOW LIVES.** This makes a WRONG chip
  // impossible at any width: from this line the chip carries nothing rather than another
  // conversation's counts. On its own it did NOT make the right counts arrive any sooner —
  // the interval below fires first at t+3000ms, never at t+0 — so for a day the chip was
  // EMPTY for up to three seconds after a switch or a launch instead of false for up to
  // three seconds. EMPTY IS STRICTLY BETTER THAN FALSE, which is why that half landed on
  // its own: a chip that says nothing tells him nothing, and a chip that says "2 working ·
  // 1 waiting for you" about the conversation he just left tells him something untrue.
  //
  // THE SECOND HALF IS NOW HERE TOO — the awaited `pollWorkerStatus()` further down this
  // function, where its own block states the cost that held it back and what re-deriving it
  // came to (esc-20260920T075635Z-0f2cba02). The pair is what this function promises: the
  // chip is never another conversation's, and it is this conversation's in the first
  // rendered second.
  workerCounts = { active: 0, livenessUnknown: 0 };
  quotaActivity = { held: [], released: [] };
  assignments = {rows: []};
  // The previous company's offer must not remain clickable while activation is pending.
  el("first-run").hidden = true;
  firstRunState = null;
  ++firstRunRead;
  drillItems = [];
  timelineModel = cached ? cached.model : window.RichTimeline.createModel();
  if (!cached) window.RichTimeline.bind(timelineModel, row.entity_id, threadId, row.binding_revision);
  techy = cached ? cached.techy : null;
  renderTechyChip();
  renderTechyState(null);
  renderBetweenTurns(null);
  renderDrillChip();
  closeSlideOver();
  closeThreadMenu();
  // The pane is about a worker in the thread being LEFT. Carrying it across would put one
  // entity's worker beside another entity's conversation — the exact shape of leak every
  // guard in this build exists to stop.
  closeWorkerInspector();
  if (isNarrow()) setRailOpen(false);

  if (!row.entity_id) {
    // A pre-entity thread is never activated: `Spine::switch_thread` would refuse it
    // anyway (an unbound thread cannot become the active context), and asking would put
    // an error in the log for a state we can already see. Render the calm state instead.
    activeContext = null;
    showUnboundView(row);
    renderRail();
    return;
  }

  openingThread = { threadId, previousModel, cached: !!cached, startedAt: Date.now(), quietAnnounced: false };
  inputEl.value = drafts.get(threadId) || "";
  sendBlockedReason = null;
  inputEl.disabled = false;
  autoGrow();
  composerBlockedEl.hidden = true;
  composerScopeEl.hidden = true;
  setMainView("opening");
  showVoiceDraftLine();
  if (opts.voiceDraft) parkViewStateNow();
  renderScopeHeader();
  syncComposerMode();
  renderRail();
  // THE CARET IS ALREADY IN THE BOX (round 51, his note: "The cursor should be blinking in
  // front of 'Type here' so that the user doesn't have to click into the input field but can
  // start typing right away"). A conversation he opened by hand takes the keyboard to its box.
  if (!opts.restore) inputEl.focus({ preventScroll: true });
  startOrStopWaitTimer();
  announce("Opening conversation.");
  // THE SENDS HE PRESSED BEFORE THE LAUNCH HAD A CONVERSATION OPEN go now, the moment there is
  // one to send them to, in the order he pressed them, and BEFORE this function awaits anything:
  // from the line that set `activeThreadId` above, a later Send goes straight out, so the held
  // ones must be issued first or his messages reach Rich out of order (second review
  // rv-20261020T181204Z-11d18147-df79). Each is an ordinary send in the opening window, which is
  // honored (slow-bridge check 3), and none is dropped (handover review
  // rv-20261020T191206Z-fa2ee4a4-778c: a correction pressed second must never be dropped).
  // ISSUING THEM IN ORDER IS NOT ENOUGH: they go out in line, each after Rich has accepted the
  // one before (see `sendLine`), because two calls issued together reach him in either order
  // (nightly 69, esc-20261020T225934Z-0d59dda7). Every send is still dispatched here, now, so
  // each bubble is on screen at once.
  // Exactly the words at each press; whatever he has typed since stays in the box.
  const heldSends = launchSendsHeld;
  if (heldSends.length) launchSendStatus = "opening chat";
  launchSendsHeld = [];
  for (const held of heldSends) {
    held.result = dispatchSend(timelineModel, threadId, held, true);
  }
  // Paint once the held messages belong to this model. Painting the empty
  // destination first leaves a blank pane until the next scheduled render.
  flushRender();
  try {
    await switchThreadInOrder(threadId);
  } catch (e) {
    if (stale()) return;
    showUnboundView(row, String(e));
    renderRail();
    return;
  }
  // A NEWER PRESS HAS TAKEN THE SCREEN. Everything below paints, so this chain stops here
  // rather than painting an older thread over a newer one — and the newer chain's own
  // `switch_thread` is queued behind ours, so the backend ends on the newer one too.
  if (stale()) return;

  await refreshActiveContext();
  if (stale()) return;
  // The fence comes from the AUTHORITATIVE binding, not from this file's idea of what is
  // selected: `bindingRevision` is the activation revision, and every live event is measured
  // against it as a STALENESS floor (never an equality key — see `accepts()` in timeline.js).
  window.RichTimeline.bind(
    timelineModel,
    activeContext ? activeContext.entity_id : row.entity_id,
    threadId,
    activeContext ? activeContext.binding_revision : row.binding_revision
  );
  // THIS thread's techy answer, read before the load that depends on it. A per-thread
  // override is per thread, so it is never carried over from the one being left.
  await refreshTechy(threadId);
  if (stale()) return;
  await loadTimeline();
  if (stale()) return;
  if (mainView !== "opening") return; // loadTimeline fell into the unbound state
  drafts.set(threadId, inputEl.value); // typing while opening belongs to this destination
  showConversationView();
  renderRail();
  restoreThreadViewState(threadId);
  resetWaitBandForThread();
  scheduleRender();
  // **AND THE CHIP CARRIES THIS THREAD'S WORK IN THE FIRST RENDERED SECOND, not the fourth.**
  //
  // The synchronous head above clears all four pieces of state `renderDrillChip` reads, so from
  // there the chip is EMPTY rather than wrong (10e6e426). Empty is better than false and it is
  // still not right: the refill was on a free-running 3,000 ms interval with NO leading call,
  // so after every launch and every conversation switch the status line he reads most often
  // said nothing at all about work that was already running, for up to three seconds. Measured
  // on this tree before this line existed — `techy.js:261-273`'s probe read `⋯ 1 working · 1
  // done · 1 I can't see` as ABSENT at the shutter and PRESENT 1.6 s later.
  //
  // ONE AWAITED CALL, AND IT IS BOUNDED BY CONSTRUCTION rather than by hope. Every command it
  // issues is non-blocking on the spine BY DESIGN, so it cannot hold `renderFirstRunNotice()`
  // below behind a model turn: `get_worker_status` reads `TurnControl` and never the spine
  // (`src-tauri/src/main.rs:3388-3399` — "Taking the spine lock here would make the worker chip
  // block until Rich finished"), and `get_work_status` and `get_assignments` take the spine
  // with `try_lock` and answer in a sentence rather than waiting (`main.rs:3411`, `main.rs:3557`).
  // Three non-blocking round trips, never a turn.
  //
  // AWAITED rather than fired and forgotten, because `openThread` is what every caller and
  // every driver awaits: awaiting it here makes "the thread is open" and "the chip is right"
  // the same instant instead of two instants a scheduler apart. It carries its own
  // `workStatusRead` ticket, so a second switch landing mid-flight still discards the older
  // answer.
  //
  // Placed after restoring the thread view (which puts the draft back in its composer)
  // left it) and BEFORE `renderFirstRunNotice`, so the chip arrives with the conversation
  // rather than behind the onboarding question that may follow it.
  await pollWorkerStatus();
  // WHERE ONBOARDING STANDS FOR THIS THREAD'S COMPANY. Re-derived on every thread open
  // rather than once at boot, because a thread's company is immutable and moving between
  // threads can move between companies — a notice left over from the last one would be a
  // claim about a company it was not derived for.
  await renderFirstRunNotice();
  // Round 70: the tools note, if Rich is reading up here and it was never made, and the line
  // above the message box, if he came back here with his questions.
  maybeOfferTools(false);
  paintVoiceHint();
  // **WHAT LANDED WHILE HE WAS NOT LOOKING** (background-work spec §3.4 and §0 row 6).
  //
  // This is the durable half of the return path, and it is the half that works when the
  // pushed event could not: it reads the notices held on this thread's assignments, which
  // survive him closing the window, switching conversations, or quitting and coming back.
  // The backend marks each one delivered as it hands it over, so it is said once.
  //
  // AFTER the thread is on screen, deliberately: a notice is a line in a conversation he
  // is looking at, and §3.5's rule is that he is told when he is listening.
  drainWorkNotices();
  // Returning to a thread whose turn is still streaming picks its live state back up (§2:
  // "return to a running thread without losing its live state") — `loadTimeline` already
  // called `reviveLiveTurns()`, so the duration row resumes ticking from the real
  // `startedAt` rather than restarting or reading `Status unavailable`.
}

// With one company, launch can open its draft immediately. With several,
// leave the sidebar and composer available until a Send needs a destination.
function needsLaunchChat() {
  return !!theOnlyCompany() || launchSendsHeld.length > 0;
}

/// §3.3: choose a company for this chat without defaulting to the last one.
function startNewThreadFlow() {
  if (!activeThreadId && !draftEntityId) launchNeedsCompany = true;
  if (launchSendsHeld.length) launchSendStatus = "waiting for company";
  openEntityPicker((entityId) => showEntityView(entityId, "new"), {
    onCancel: cancelLaunchSends,
    keepComposer: launchNeedsCompany,
  });
}

// ---------------------------------------------------------------------------------------
// "+ NEW CHAT OR COMPANY" — design round 32, built to the mockup the CEO approved on
// 2026-10-19 (`richos-hq/design/mockups/rounds/round-32/`). His words: the button "must become
// "+ New chat or company" and work in a way that's intuitive and doesn't suck."
//
// A click opens a small menu right under the button: "New chat in" and each of his companies
// (one click starts a new chat there), then "New company", which turns the same menu into the
// app's own company form (`#entity-add`, moved in from the company dialog and back out when the
// menu closes, so there is one form, one set of refusals and one folder chooser). ⌘N is the
// same door: with one company it starts the chat at once, as it always has (`theOnlyCompany`);
// with more it opens this menu on the first company. Arrow keys move, Enter picks, Escape closes
// (`POPUP_CLOSERS`).
//
// An unaddressed Send and the §21 unbound screen's button keep `startNewThreadFlow`: they
// ask on the app's behalf, and the round changed only the doors he opens himself.
// ---------------------------------------------------------------------------------------

const IS_MAC = /Mac|iPhone|iPad/.test(navigator.platform || "");
const NEW_CHAT_KEY = IS_MAC ? "⌘N" : "Ctrl+N";

/// A new chat in one company: its "New chat" row at the top of its section (opened if it was
/// collapsed) and its new-chat screen, composer focused.
function startNewChatIn(entityId) {
  closeNewChatMenu();
  if (isCollapsed(entityId)) toggleEntityCollapsed(entityId);
  arrivedDraft = { id: entityId, at: Date.now() };
  showEntityView(entityId, "new");
}

/// Where the company form lives when it is not in the menu, so it goes back exactly there.
const entityAddHome = { parent: entityAddEl.parentNode, next: entityAddEl.nextSibling };

function formInMenu() {
  return newChatMenuEl.contains(entityAddEl);
}

/// Put the company form back in the company dialog, as that dialog expects to find it.
function returnCompanyForm() {
  if (!formInMenu()) return;
  entityAddHome.parent.insertBefore(entityAddEl, entityAddHome.next);
  entityAddEl.hidden = true;
  entityAddLeadEl.hidden = false;
  entityAddCancelEl.hidden = true;
  entityAddErrorEl.hidden = true;
  entityAddErrorEl.textContent = "";
}

/// The control the menu hangs from: the rail's button, or, while the sidebar is hidden (its
/// toggle or ⌘⇧S, then ⌘N), the sidebar toggle at the top of the conversation, which is on
/// screen and is the way back to the rail. Anchored to the hidden button the menu would open
/// off the left edge of the window (mid-job review rv-20261019T132219Z-c8964a8e-f9d9).
function newChatMenuAnchor() {
  return railOpen ? railNewThreadBtn : railToggleBtn;
}

function placeNewChatMenu() {
  const r = newChatMenuAnchor().getBoundingClientRect();
  const width = newChatMenuEl.offsetWidth || 304;
  newChatMenuEl.style.left = Math.round(Math.max(8, Math.min(r.left, window.innerWidth - width - 8))) + "px";
  const top = Math.round(r.bottom + 6);
  newChatMenuEl.style.top = top + "px";
  // Never past the foot of the window: at 150% text in a small window the company form with
  // its refusal is taller than the room under the button, and it scrolls inside itself so Add
  // and Cancel stay reachable (mid-job review rv-20261019T142223Z-c855f9a6-d96d).
  newChatMenuEl.style.maxHeight = Math.max(120, window.innerHeight - top - 8) + "px";
}

function menuItem(iconName, name, attrs, kbd) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "m-item";
  b.setAttribute("role", "menuitem");
  for (const [k, v] of Object.entries(attrs)) b.setAttribute(k, v);
  b.appendChild(icon(iconName));
  const n = document.createElement("span");
  n.className = "m-name";
  n.textContent = name;
  b.appendChild(n);
  if (kbd) {
    const k = document.createElement("kbd");
    k.textContent = kbd;
    b.appendChild(k);
  }
  return b;
}

/// The menu's list: "New chat in", each company, a rule, "New company". With exactly one
/// company that company's row carries the key, because ⌘N is exactly that row.
function openNewChatMenu(focusFirst) {
  window.RichNavMore?.stepAside();
  // The menu lives in `#app`, which the home screen holds inert under its own z-index; Home
  // gives way before the menu opens, as the old company picker's overlay made it do
  // (handover review rv-20261019T154229Z-07a5b039-1c33).
  if (homeIsUp()) window.RichHome.hide("new-chat-menu");
  returnCompanyForm();
  closeThreadMenu();
  hideRailTip();
  const groups = orderedCompanyGroups();
  newChatMenuEl.className = "menu new-chat-menu";
  newChatMenuEl.setAttribute("role", "menu");
  newChatMenuEl.setAttribute("aria-label", "New chat or company");
  newChatMenuEl.replaceChildren();
  if (groups.length) {
    const label = document.createElement("p");
    label.className = "m-label";
    label.textContent = "New chat in";
    label.setAttribute("aria-hidden", "true");
    newChatMenuEl.appendChild(label);
    for (const g of groups) {
      const item = menuItem("folderOpen", g.entity.display_name, { "data-company": g.entity.id, "aria-label": "New chat in " + g.entity.display_name }, groups.length === 1 ? NEW_CHAT_KEY : null);
      item.addEventListener("click", () => startNewChatIn(g.entity.id));
      newChatMenuEl.appendChild(item);
    }
    const sep = document.createElement("div");
    sep.className = "m-sep";
    sep.setAttribute("role", "separator");
    newChatMenuEl.appendChild(sep);
  }
  const add = menuItem("folderPlus", "New company", { "data-new-company": "" });
  add.addEventListener("click", openNewCompanyForm);
  newChatMenuEl.appendChild(add);
  newChatMenuEl.hidden = false;
  placeNewChatMenu();
  railNewThreadBtn.setAttribute("aria-expanded", "true");
  if (focusFirst) newChatMenuEl.querySelector(".m-item").focus();
}

/// "New company": the same menu becomes the company form, with a back arrow to the list.
function openNewCompanyForm() {
  if (newChatMenuEl.hidden) openNewChatMenu(false);
  newChatMenuEl.className = "menu new-chat-menu is-form";
  newChatMenuEl.setAttribute("role", "dialog");
  newChatMenuEl.setAttribute("aria-label", "New company");
  newChatMenuEl.replaceChildren();
  const head = document.createElement("div");
  head.className = "m-head";
  const back = document.createElement("button");
  back.type = "button";
  back.className = "m-back";
  back.setAttribute("aria-label", "Back");
  back.appendChild(icon("back"));
  back.addEventListener("click", () => openNewChatMenu(true));
  head.appendChild(back);
  const title = document.createElement("p");
  title.className = "m-title";
  title.textContent = "New company";
  head.appendChild(title);
  newChatMenuEl.appendChild(head);
  newChatMenuEl.appendChild(entityAddEl);
  entityAddEl.hidden = false;
  entityAddLeadEl.hidden = true;
  entityAddCancelEl.hidden = false;
  entityAddErrorEl.hidden = true;
  entityAddErrorEl.textContent = "";
  placeNewChatMenu();
  entityAddNameEl.focus();
}

window.addEventListener("richos:add-company", openNewCompanyForm);

function closeNewChatMenu(refocus) {
  if (newChatMenuEl.hidden) return;
  const hadFocus = newChatMenuEl.contains(document.activeElement);
  newChatMenuEl.hidden = true;
  returnCompanyForm();
  newChatMenuEl.replaceChildren();
  railNewThreadBtn.setAttribute("aria-expanded", "false");
  if (refocus || hadFocus) newChatMenuAnchor().focus({ preventScroll: true });
}

railNewThreadBtn.addEventListener("click", (e) => {
  if (!newChatMenuEl.hidden) return closeNewChatMenu();
  // A click from the keyboard (Enter or Space: `detail` 0) puts focus in the menu.
  openNewChatMenu(e.detail === 0);
});
entityAddCancelEl.addEventListener("click", () => closeNewChatMenu(true));
newChatMenuEl.addEventListener("keydown", (e) => {
  if (newChatMenuEl.classList.contains("is-form")) return;
  const items = Array.from(newChatMenuEl.querySelectorAll(".m-item"));
  const at = items.indexOf(document.activeElement);
  let next = -1;
  if (e.key === "ArrowDown") next = (at + 1) % items.length;
  else if (e.key === "ArrowUp") next = (at - 1 + items.length) % items.length;
  else if (e.key === "Home") next = 0;
  else if (e.key === "End") next = items.length - 1;
  if (next < 0) return;
  e.preventDefault();
  items[next].focus();
});
// Opened with the pointer, the menu leaves focus where it was; the first arrow key then moves
// it into the menu, so a hand that switches to the keyboard is not stranded outside it
// (mid-job review rv-20261019T142223Z-c855f9a6-d96d).
document.addEventListener("keydown", (e) => {
  if (newChatMenuEl.hidden || newChatMenuEl.classList.contains("is-form")) return;
  if (newChatMenuEl.contains(document.activeElement)) return;
  if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
  const items = newChatMenuEl.querySelectorAll(".m-item");
  if (!items.length) return;
  e.preventDefault();
  items[e.key === "ArrowDown" ? 0 : items.length - 1].focus();
});
document.addEventListener("pointerdown", (e) => {
  if (newChatMenuEl.hidden) return;
  if (newChatMenuEl.contains(e.target) || railNewThreadBtn.contains(e.target)) return;
  closeNewChatMenu();
});
window.addEventListener("resize", () => {
  if (!newChatMenuEl.hidden) placeNewChatMenu();
});

/// ⌘N. One company: a new chat there, at once. Two or more: the menu, on the first company.
/// None: the menu, whose one row is "New company".
function newChatShortcut() {
  const only = theOnlyCompany();
  if (only) return startNewChatIn(only);
  openNewChatMenu(true);
}

// ---- the rail's instant tooltip (round 32) ---------------------------------------------
//
// His words: hovering the plus on a company "must instantly show a tooltip that says "+ New
// chat"". So it is shown from the pointer's own event, in the same task, with no delay and no
// transition: on screen in the frame the pointer arrives in. Keyboard focus shows it too.
// `title` was not usable: WebKit holds a native tooltip back for about a second.
function showRailTip(target) {
  railTipFor = target;
  railTipEl.textContent = target.dataset.tip;
  railTipEl.hidden = false;
  const r = target.getBoundingClientRect();
  const above = target.dataset.tipPos === "above";
  railTipEl.classList.toggle("is-above", above);
  railTipEl.style.left = Math.round(above ? r.left + r.width / 2 - railTipEl.offsetWidth / 2 : r.right + 10) + "px";
  railTipEl.style.top = Math.round(above ? r.top - railTipEl.offsetHeight - 10 : r.top + r.height / 2 - railTipEl.offsetHeight / 2) + "px";
  target.setAttribute("aria-describedby", "rail-tip");
}

/// Reposition a tip when another section moved. Its owner stays mounted
/// unless the company itself went away.
function keepRailTip() {
  if (!railTipFor) return;
  if (railTipFor.isConnected && railTipFor.matches(":hover, :focus")) showRailTip(railTipFor);
  else hideRailTip();
}

function hideRailTip() {
  if (railTipFor) railTipFor.removeAttribute("aria-describedby");
  railTipFor = null;
  railTipEl.hidden = true;
}

railNavEl.addEventListener("pointerover", (e) => {
  const t = e.target instanceof Element ? e.target.closest("[data-tip]") : null;
  if (t && t !== railTipFor) showRailTip(t);
  else if (!t && railTipFor && railTipFor !== document.activeElement) hideRailTip();
});
railNavEl.addEventListener("pointerleave", () => {
  if (railTipFor && railTipFor !== document.activeElement) hideRailTip();
});
railNavEl.addEventListener("focusin", (e) => {
  const t = e.target instanceof Element ? e.target.closest("[data-tip]") : null;
  if (t) showRailTip(t);
  else hideRailTip();
});
railNavEl.addEventListener("focusout", (e) => {
  if (e.target === railTipFor) hideRailTip();
});
railNavEl.addEventListener("scroll", hideRailTip, { passive: true });

/// **A QUESTION WITH ONE ANSWER IS NOT A QUESTION** — Ray's candidate-.11 defect 3.5:
/// *"the dialog is shown when there is exactly one choice."*
///
/// §21's rule against defaulting to the last company applies when there is a choice.
/// With exactly one company on the install
/// there is nothing to choose between: filing the thread there is not a default, a guess or a
/// memory of what he did last — it is the only place the thread can go, and the picker's own
/// list has one row whose only effect is to close the dialog.
///
/// **It applies to the THREAD question only.** The first-run question — *"Which company is this
/// copy of Rich for?"* — keeps its dialog at one company, because that screen is not only a
/// list: it carries the add-a-company form ("Not one of these? Add it here."), the account note
/// and the "Not now" deferral, and it is the answer to a question he is being asked once and
/// remembered by. `forCompany` is the flag that already decides all three of those, so it
/// decides this too and the four cannot come apart.
function theOnlyCompany() {
  const groups = (navTree && navTree.groups) || [];
  return groups.length === 1 ? groups[0].entity.id : null;
}

/// §3.3 step 4: a provisional title from the first message. Haiku then writes the fitting
/// title from the whole message (`thread_title.rs`, CEO 2026-10-19), which the rail shows in
/// its place unless he has renamed the conversation (`nav.rs` `display_title`).
function provisionalTitle(text) {
  const firstLine = text.split("\n")[0].trim();
  return firstLine.length > 48 ? firstLine.slice(0, 47).trimEnd() + "…" : firstLine || "New thread";
}

async function refreshNavigation() {
  let latest;
  try {
    latest = await Bridge.invoke("navigation_tree");
  } catch (_) {
    return;
  }
  // The desk sequences reads and observer events together. A later request
  // still in flight cannot supersede the row we just created. Only a newer
  // snapshot already applied can do that.
  applyNavigationSnapshot(latest);
}

function applyNavigationSnapshot(latest) {
  if (!latest || latest.sequence <= navTree.sequence) return;
  const wasPaused = balancePaused();
  navTree = latest;
  if (navTree.active && (!activeThreadId || navTree.active.thread_id === activeThreadId) &&
      (!activeContext || navTree.active.binding_revision >= activeContext.binding_revision)) {
    activeContext = navTree.active;
  }
  renderRail();
  renderScopeHeader();
  paintEntityPickerCounts();
  if (mainView === "conversation") {
    window.RichChatList.paintBand(threadRow(activeThreadId));
    if (wasPaused !== balancePaused()) {
      renderWaitBand();
      renderDrillChip();
    }
    window.RichChatList.markVisible(timelineModel, threadRow(activeThreadId));
  }
}

async function refreshActiveContext() {
  const ticket = navTicket;
  let context = null;
  try { context = await Bridge.invoke("active_context"); } catch (_e) { /* fail closed */ }
  if (ticket !== navTicket) return;
  // A background creation can briefly own the native context during a
  // hand switch. Never bind the visible chat to that other company.
  const row = threadRow(activeThreadId);
  activeContext = context && row && context.thread_id !== row.id
    ? { thread_id: row.id, entity_id: row.entity_id, binding_revision: row.binding_revision }
    : context;
  renderScopeHeader();
}

// ---------------------------------------------------------------------------------------
// THE CONVERSATION TIMELINE (§5, §6, §15) — slice 5 of §24
//
// The render moved out of this file into `timeline.js`, which owns the model and the DOM.
// What stays here is the WIRING: the two sources that feed the model, and the four
// non-timeline concerns (rail marks, voice, drill chip, proactive) that were already here.
//
// TWO SOURCES, ONE MODEL, SAME ITEM IDS:
//
//   1. `get_timeline` — the durable snapshot (§14 step 2). Gated in Rust by
//      `Timeline::view(ViewMode::Ceo)`, which REMOVES technical items and technical detail
//      rather than masking them, so this file is never handed a raw command to leak.
//   2. the seven additive `rich://` events (app/STREAMING.md). Every payload carries the ECS
//      fence and a `visibility` that is always `"ceo"` on this family.
//
// The four original events (`turn-started` / `chunk` / `turn-completed` / `turn-error`) are
// STILL SUBSCRIBED but no longer render the conversation. They keep exactly the two jobs
// the typed family does not cover: the rail's per-thread live marks (§3.2's `unseen` needs
// a "completed while you were elsewhere" signal that `thread-summary-updated` deliberately
// does not emit) and the reconciliation reload at turn end. Rendering from both families
// would draw Rich's reply twice.
// ---------------------------------------------------------------------------------------

/// The model for the SELECTED thread. One thread, one model: a background thread's live
/// state is tracked in `sessionLiveTurns` below and revived when it is opened.
let timelineModel = window.RichTimeline.createModel();
/// CEO messages the CEO has expanded past §5.1's line clamp. Survives re-render.
const expandedMessages = new Set();
let sessionAvatarShown = false; // the Rich Hand mark shows once per session, on his first line
let renderPending = false; // rAF coalescing (§15: "at most once per animation frame")
const proseDirty = new Set(); // message ids whose text changed since the last flush
let timerHandle = null;

/// TURNS THAT ARE LIVE IN THIS SESSION, across every thread.
///
/// This is the only thing that distinguishes "a turn that is running right now" from "a
/// turn that was `in_flight` on disk when RichOS last closed" — the durable record looks
/// identical for both, and §14 forbids guessing ("Never infer that a turn completed because
/// the app was closed"). Written from the control snapshot and `rich://turn-status` events; nothing
/// here is started, cleared or aged by a timer.
const sessionLiveTurns = new Map(); // turnId -> { threadId, startedAt }
let eventsDuringHydration = null;

/// Re-apply this session's knowledge of what is running on top of a fresh snapshot.
/// Without it, switching away from a working thread and back would show its live turn as
/// `Status unavailable` — technically the honest read of the durable record alone, but a
/// lie in a session that is watching the turn stream.
function reviveLiveTurns() {
  for (const [turnId, live] of sessionLiveTurns) {
    if (live.threadId !== timelineModel.threadId) continue;
    const t = timelineModel.turns.get(turnId);
    if (!t) continue;
    if (t.status === "completed" || t.status === "interrupted") continue;
    t.live = true;
    if (typeof live.startedAt === "number") t.startedAt = live.startedAt;
  }
  // The band belongs to the thread ON SCREEN, so a reload or a thread switch re-derives it
  // from the model that was just applied rather than carrying the previous thread's across.
  resetWaitBandForThread();
}

// ---- scroll (§15) ----------------------------------------------------------------------

const STUCK_TO_BOTTOM_PX = 48;
let followBottom = true;
let lastPin = null;

function pinConversationEnd() {
  let end = conversationEl.scrollHeight - conversationEl.clientHeight;
  // A picture Rich marked arrives after his words. Following it never pushes them away.
  const turn = [...messagesEl.querySelectorAll(".tl-turn")].pop();
  const words = turn?.querySelector(".vision-copy") && turn.querySelectorAll(".tl-prose")[0];
  if (words) {
    const top = words.getBoundingClientRect().top - conversationEl.getBoundingClientRect().top + conversationEl.scrollTop - 36;
    end = Math.max(conversationEl.scrollTop, Math.min(end, top));
  }
  conversationEl.scrollTop = end;
  lastPin = { top: conversationEl.scrollTop, height: conversationEl.scrollHeight };
}

function atBottom() {
  return conversationEl.scrollHeight - conversationEl.scrollTop - conversationEl.clientHeight <= STUCK_TO_BOTTOM_PX;
}

function scrollToBottom() {
  pinConversationEnd();
  followBottom = true;
  updateJumpButton();
}

/// §15: "Render `Jump to latest` as a small circular down-arrow centered just above the
/// composer. Keep it visible while the viewport is detached from the bottom." Activating it
/// scrolls to the latest MEANINGFUL item, not merely the last pixel — so it lands on the
/// last turn's top edge when that turn is taller than the viewport, and on the bottom
/// otherwise.
function updateJumpButton() {
  jumpLatestBtn.hidden = followBottom || atBottom();
}

function jumpToLatest() {
  const sections = messagesEl.querySelectorAll(".tl-turn");
  const last = sections[sections.length - 1];
  followBottom = true;
  if (last && last.offsetHeight > conversationEl.clientHeight) {
    conversationEl.scrollTop = last.offsetTop - 24;
  } else {
    pinConversationEnd();
  }
  updateJumpButton();
}

// A RESIZE IS NOT THE READER SCROLLING. Narrowing a pane or the window rewraps the thread with
// no render: measured on shot 8 of memory-strategy.js (a5f25ec59), scrollHeight 1730 -> 2058
// while scrollTop stayed put or WebKit moved it by one 29px line, so a reader who was at the
// bottom was left up to four lines above it, and WebKit's own move reached the listener below
// as a scroll and dropped `followBottom`, which put up the jump-down button. So the
// conversation's box is remembered, a scroll that arrives with a different box while following
// is the resize's and is put back at the bottom, and a resize with no scroll at all is caught
// by the observer.
let laidOut = null;
const layoutKey = () => `${conversationEl.clientWidth}x${conversationEl.clientHeight}/${messagesEl.clientWidth}`;

conversationEl.addEventListener("scroll", () => {
  const key = layoutKey(), resized = laidOut !== null && key !== laidOut;
  laidOut = key;
  // A pending card can grow between our own scroll write and delivery
  // of its scroll event. Only follow that growth at the exact position
  // we set. A reader who moved up must keep control of the viewport.
  const grewAtPin = lastPin && conversationEl.scrollTop === lastPin.top &&
    conversationEl.scrollHeight > lastPin.height;
  lastPin = null;
  if (followBottom && (resized || grewAtPin)) pinConversationEnd();
  // §15: "while the user is at the bottom, follow streaming content; when the user scrolls
  // up, stop auto-following."
  else followBottom = atBottom();
  updateJumpButton();
  // Capture while visible. Only the storage write waits for the debounce.
  rememberScrollPosition();
  parkViewStateSoon();
});

if (window.ResizeObserver) {
  // Runs after layout and before paint, so the reader never sees the frame off the bottom.
  const keepBottom = new ResizeObserver(() => {
    laidOut = layoutKey();
    if (followBottom) pinConversationEnd();
    updateJumpButton();
  });
  keepBottom.observe(conversationEl);
  keepBottom.observe(messagesEl);
}

// ---- announcements (§18) ----------------------------------------------------------------
//
// The timeline itself is `aria-live="off"`. §18 requires CONTROLLED announcements — "do not
// announce every timer tick", "announce meaningful commentary when it COMPLETES, not every
// token" — and a live region wrapped around streaming text does the opposite of all of
// them. So announcements go through this one polite region, deliberately and one at a time.
function announce(text) {
  if (!text) return;
  liveRegionEl.textContent = "";
  // A same-text write is not re-announced by every screen reader; the reflow forces it.
  window.requestAnimationFrame(() => {
    liveRegionEl.textContent = text;
  });
}

// ---- the render loop ---------------------------------------------------------------------

// Keep controls under the pointer or keyboard focus stable while the user answers.
// A local answer can close the card before the bridge update arrives.
// An answer elsewhere can close the model while the old DOM still has
// focus. Hover holds only an open question. A focused editor can also
// be changing an answer that has not yet been handed off.
let pointerQuestion = null;
let questionInteractionThread = null;
let questionPaintDeferred = false;
function holdsQuestionPaint(card, focused = false) {
  if (!card || !messagesEl.contains(card)) return false;
  const item = timelineModel.items.get(card.dataset.questionItemId);
  if (card.dataset.state === "open") return (item?.question || item?.gitName)?.state === "open";
  return focused && card.dataset.state === "answered" && window.RichQuestions.isEditing(card, item?.question);
}
function answeringQuestion() {
  if (questionInteractionThread !== activeThreadId) return false;
  return holdsQuestionPaint(document.activeElement?.closest(".question-card"), true) ||
    (holdsQuestionPaint(pointerQuestion) && pointerQuestion.matches(":hover"));
}
function resumeQuestionPaint() {
  if (questionPaintDeferred && !answeringQuestion()) {
    questionPaintDeferred = false;
    scheduleRender();
  }
}
messagesEl.addEventListener("pointerover", event => {
  const card = event.target.closest(".question-card");
  if (card && card !== pointerQuestion) { pointerQuestion = card; questionInteractionThread = activeThreadId; }
});
messagesEl.addEventListener("pointerout", event => {
  if (pointerQuestion && !pointerQuestion.contains(event.relatedTarget)) { pointerQuestion = null; resumeQuestionPaint(); }
});
messagesEl.addEventListener("focusin", event => {
  if (event.target.closest(".question-card")) questionInteractionThread = activeThreadId;
});
messagesEl.addEventListener("focusout", () => queueMicrotask(resumeQuestionPaint));
document.addEventListener("richos-questions-changed", resumeQuestionPaint);
function releaseQuestionPointer() { pointerQuestion = null; resumeQuestionPaint(); }
inputEl.addEventListener("focus", releaseQuestionPointer);
inputEl.addEventListener("beforeinput", () => {
  draftBeforeInput = { key: draftAuthorshipKey(), text: inputEl.value, start: inputEl.selectionStart, end: inputEl.selectionEnd };
});
inputEl.addEventListener("input", releaseQuestionPointer);


/// A STRUCTURAL change: a new item, a snapshot, a collapse toggle. Coalesced to one frame.
function scheduleRender() {
  if (renderPending) return;
  renderPending = true;
  window.requestAnimationFrame(flushRender);
}

/// A TEXT-ONLY change: one streamed message grew. Never rebuilds, never moves focus.
let proseFlushPending = false;
function scheduleProse(messageId) {
  proseDirty.add(messageId);
  if (proseFlushPending || renderPending) return;
  proseFlushPending = true;
  window.requestAnimationFrame(() => {
    proseFlushPending = false;
    if (deferWhilePressed(messagesEl, scheduleRender)) return;
    if (answeringQuestion()) { questionPaintDeferred = true; return; }
    for (const id of proseDirty) {
      const item = timelineModel.items.get(id);
      if (!item) continue;
      // If the node is not mounted yet, fall back to a full render — which will pick the
      // accumulated text up, because the model already holds it.
      if (!window.RichTimeline.updateProse(messagesEl, id, item.text, item.closed, timelineModel.turns.get(item.turnId)?.status)) {
        scheduleRender();
        break;
      }
    }
    proseDirty.clear();
    if (callQuestions.has(activeThreadId)) paintCallCoverage();
    if (followBottom) pinConversationEnd();
  });
}

function flushRender() {
  renderPending = false;
  if (deferWhilePressed(messagesEl, scheduleRender)) return;
  if (answeringQuestion()) { questionPaintDeferred = true; return; }
  questionPaintDeferred = false;
  proseDirty.clear();
  if (mainView !== "conversation" && mainView !== "opening") return;

  // §15: "preserve viewport position when activity above collapses", and §18: "focus
  // remains stable during streaming and collapse transitions".
  const focusId = document.activeElement?.id;
  const assignment = messagesEl.contains(document.activeElement) && document.activeElement.dataset.assignment;
  const anchorTop = conversationEl.scrollTop;
  const anchorHeight = conversationEl.scrollHeight;

  const turns = window.RichTimeline.render(timelineModel, messagesEl, {
    now: Date.now(),
    expandedMessages,
    avatarAlreadyShown: sessionAvatarShown,
    // §6.4 has TWO defaults for this control — expanded while the turn is active,
    // collapsed after it settles — and the CEO's own choice overrules both. All three
    // live in `RichTimeline.isTurnExpanded`, never in a set lookup here.
    isExpanded: (turnId) => window.RichTimeline.isTurnExpanded(timelineModel, turnId),
    toggle: toggleWorkTranscript,
    rerender: scheduleRender,
    copy: copyToClipboard,
    retry: retryTurn,
    // §7.2: selecting a chip opens the read-only inspector. The renderer only makes the
    // chip a button when this exists, so a build without the pane never draws a control
    // that does nothing.
    openWorker: openWorkerInspector,
    // TECHY MODE (§3.4). All three are passed unconditionally: the renderer draws a
    // technical row only for an item that CARRIES `detail`, which only the technical view
    // supplies, so with the mode off these are never reached. Gating them on `techyOn()`
    // would put the same decision in two places and let them disagree.
    isMachineryExpanded: (id) => window.RichTimeline.isMachineryExpanded(timelineModel, id),
    toggleMachinery: (id) => {
      window.RichTimeline.toggleMachinery(timelineModel, id);
      scheduleRender();
    },
    machineryRaw: fillMachineryRaw,
    // THE OUTPUT RECORD (output side-panel PRD §6.5): a code span naming a recorded file is a
    // link to it, a turn that wrote files says *Wrote N files*, and its produced strip names
    // them. Read from the panel's own copy of `list_output`, never a second read.
    output: window.RichOutput ? window.RichOutput.links : undefined,
    // A file card whose file is gone offers "Ask Rich again" (`rich-files.js`): his words, sent.
    sendText: (text) => send(text, { pressed: "Ask Rich again" }),
    reopenThread: (threadId) => {
      window.RichOutput?.close({ keepFocus: true });
      return openThread(threadId, { reopen: true });
    },
  });
  window.RichMeetingNotes?.jobs?.(messagesEl, activeThreadId, assignments, stopAssignment);
  if (callQuestions.has(activeThreadId)) paintCallCoverage();
  // The DOM was just rebuilt; re-mark the open worker's chip.
  markSelectedChip();
  if (turns.some((t) => t.stream.some((i) => i.kind === "rich_message"))) sessionAvatarShown = true;

  // **THE FIRST-RUN GREETING IS THE "NOTHING HAS EVER HAPPENED HERE" STATE, AND A MESSAGE IN
  // FLIGHT MEANS SOMETHING HAS** — Ray's candidate-.11 defect 2.2.
  //
  // He sent into a brand-new thread and watched his message be replaced by "I'm Rich — your
  // chief of staff…" for 4.6 s (§2, frames 04 and 05). `openThread`'s carry above is what keeps
  // this model from being empty in that window; this is the floor under it, and it is the
  // statement rather than the mechanism: while a send he made is still in flight for what is on
  // screen, an empty timeline is a model being rebuilt, not a conversation that has never been
  // used, and the one thing it must never do is tell him it is the latter.
  //
  // `visiblePendingSend()` is the app's own existing answer to "is a send in flight for what he
  // is looking at" — the same predicate the wait band is drawn from — so there is no second
  // idea of it here to drift from the first.
  if (timelineModel.items.size === 0 && timelineModel.turnOrder.length === 0 && !visiblePendingSend()) {
    if (mainView === "opening") {
      const pending = document.createElement("p");
      pending.className = "thread-loading";
      pending.textContent = openingThread.cached ? "No messages in this conversation yet." : "Waiting for its saved messages";
      messagesEl.appendChild(pending);
    } else {
      renderFirstRun();
    }
  }
  // Round 70's note on the five tools, a local note after the turn it followed.
  if (mainView === "conversation") {
    renderToolsNote();
    renderFableMarkers(turns);
  }

  if (assignment) messagesEl.querySelector('[data-assignment="' + CSS.escape(assignment) + '"]')?.focus({ preventScroll: true });
  if (focusId) {
    const again = messagesEl.querySelector('[id="' + focusId.replace(/(["\\])/g, "\\$1") + '"]');
    if (again) again.focus({ preventScroll: true });
  }

  if (pendingScrollRestore && pendingScrollRestore.threadId === timelineModel.threadId) {
    // §15, applied to the thread's OWN rendered DOM. The height anchor below is deliberately
    // skipped here: it measures a change in THIS thread's content, and across a thread
    // switch the two heights belong to two different conversations.
    const want = pendingScrollRestore.top;
    pendingScrollRestore = null;
    conversationEl.scrollTop = want === null ? conversationEl.scrollHeight : want;
    followBottom = atBottom();
  } else if (followBottom) {
    pinConversationEnd();
  } else {
    // Keep the same content under the CEO's eye when something above changed height.
    conversationEl.scrollTop = anchorTop + (conversationEl.scrollHeight - anchorHeight);
  }
  if (window.RichChatList.afterPaint(timelineModel, messagesEl, mainView === "conversation" && !pendingSearchAnchor)) followBottom = false;
  if (mainView === "conversation") window.RichChatList.markVisible(timelineModel, threadRow(activeThreadId));
  if (pendingSearchAnchor && pendingSearchAnchor.ticket !== navTicket) pendingSearchAnchor = null;
  if (pendingSearchAnchor && pendingSearchAnchor.thread_id === timelineModel.threadId) {
    const { turn_id, message_id } = pendingSearchAnchor;
    pendingSearchAnchor = null;
    const target = message_id === null
      ? window.RichTimeline.turnAnchor(messagesEl, turn_id)
      : window.RichTimeline.searchMessageAnchor(messagesEl, turn_id, message_id);
    if (target) {
      followBottom = false;
      target.scrollIntoView({ block: "center" });
    }
  }
  updateJumpButton();
  startOrStopTimer();
}

/// §6.2: "The active label updates once per second… When the window is backgrounded, stop
/// animation ticks. Recompute from timestamps when it becomes visible again."
///
/// One interval for the whole timeline, and it exists ONLY while something is live — an
/// idle thread runs no timer at all.
function startOrStopTimer() {
  // §58 gave a row a second reason to tick — a question of his still being answered, on a
  // turn that completed seconds after he sent it. The test lives beside `updateTimers`' own
  // so the two cannot drift into different answers.
  const anyLive = window.RichTimeline.hasLiveRow(timelineModel);
  if (anyLive && !timerHandle && !document.hidden) {
    timerHandle = window.setInterval(() => {
      window.RichTimeline.updateTimers(timelineModel, messagesEl, Date.now());
    }, 1000);
  } else if ((!anyLive || document.hidden) && timerHandle) {
    window.clearInterval(timerHandle);
    timerHandle = null;
  }
}

document.addEventListener("visibilitychange", () => {
  // Recompute from timestamps the instant we are visible again — the display was DERIVED
  // from `startedAt`, never accumulated, so nothing was lost by not ticking.
  if (!document.hidden) window.RichTimeline.updateTimers(timelineModel, messagesEl, Date.now());
  startOrStopTimer();
  // AND THE BAND KEEPS THE SAME CLOCK — it was not in this handler, and `startOrStopWaitTimer`
  // is the only `document.hidden` test in this file that nothing was calling when that value
  // changed. Its own comment says "dead stopped while the window is hidden … recompute from
  // timestamps on return, never accumulate", and neither half could happen: the band's
  // one-second interval ran on for as long as the window stayed hidden, and on return the
  // elapsed it displayed was whatever the last tick had left there until the next one.
  //
  // MEASURED, 2026-09-20, same-source runs of `memory-strategy.js`: `ms-03` differed between
  // two runs in 99 pixels inside a 10x15 box at x[1162..1171] — `25s` in one run and `26s` in
  // the next — and `ms-01` carries the same element reading `2s`. `lib/harness.js`'s
  // `pinClock` puts the whole surface at the fixture's instant THROUGH THIS HANDLER, which is
  // why it reached every timer in the timeline and not the one in the band directly above the
  // composer. One recompute here, in the product's own path, rather than a second clock
  // anywhere in the suites.
  if (!document.hidden) renderWaitBand();
  startOrStopWaitTimer();
});

function toggleWorkTranscript(turnId) {
  // Both directions are recorded EXPLICITLY (`expanded` / `collapsed`) rather than as the
  // presence or absence of one flag, because §6.4's default is different while the turn is
  // running: without a positive record of "the CEO closed this", a mid-turn collapse would
  // be re-opened by the live default on the very next render. `toggleTurn` also marks the
  // turn settled, so a deliberate open survives the post-completion collapse.
  window.RichTimeline.toggleTurn(timelineModel, turnId);
  scheduleRender();
}

async function copyToClipboard(text, button) {
  try {
    await navigator.clipboard.writeText(text);
    const was = button.textContent;
    button.textContent = "Copied";
    window.setTimeout(() => {
      button.textContent = was;
    }, 1200);
  } catch (_e) {
    /* a refused clipboard is not worth an error state */
  }
}

/// §21 "Turn failure": "Start a new turn with the existing context". The CEO's original
/// words are put back in the composer rather than resent silently — resending is an action
/// with side effects, and it is his to take.
function retryTurn(turn) {
  if (turn.user && turn.user.text) {
    inputEl.value = turn.user.text;
    autoGrow();
  }
  inputEl.focus();
}

/// The first thing Rich says, in two pieces because the second one is a PROMISE about a
/// control. Kept apart so the promise can be withheld without rewriting the greeting.
const GREETING =
  "I'm Rich, your chief of staff. Tell me what you're working on and I'll take it from there.";
const GREETING_VOICE_INVITE = "You can type or tap ◉ to talk to me.";

function renderFirstRun() {
  // Authored, in Rich's voice — never a blank screen. Client-side only.
  messagesEl.innerHTML = "";
  const art = document.createElement("article");
  art.className = "tl-rich";
  const sr = document.createElement("span");
  sr.className = "sr-only";
  sr.textContent = "Rich said";
  art.appendChild(sr);
  const meta = document.createElement("div");
  meta.className = "tl-rich-meta";
  meta.appendChild(window.RichProfile.identity(true));
  art.appendChild(meta);
  const body = document.createElement("div");
  body.className = "tl-prose";
  // THE GREETING NEVER INVITES A CONTROL THAT IS NOT THERE.
  //
  // It was one sentence ending "You can type, or tap ◉ to talk to me." — and on a
  // customer's fresh Mac there is no speech model, so ◉ opened a hot microphone, said
  // "listening…", and never transcribed and never said it could not (ray-opus-a1,
  // published v1.0.0, 2026-09-04). An app that names a control in its first sentence has
  // promised that control works.
  //
  // So the invitation is a SECOND sentence, appended only when `voice_readiness` says this
  // machine can actually turn speech into words — the same answer that decides whether the
  // button exists at all. Where voice is off, nothing here mentions it: a stranger cannot
  // miss a feature he was never offered, and he can very much notice one that pretends.
  body.textContent = voiceAvailable ? GREETING + " " + GREETING_VOICE_INVITE : GREETING;
  // The ◉ in the invitation is drawn as the Talk-to-Rich button's own icon (D17).
  window.RichTimeline.inlineTalkIcon(body);
  art.appendChild(body);
  messagesEl.appendChild(art);
  sessionAvatarShown = true;
}

// ---------------------------------------------------------------------------------------
// THE FIVE TOOLS, INTRODUCED WHILE RICH READS UP (round 70, richos-hq
// design/mockups/rounds/round-70, steps 7, 8 and 10; the CEO, 2026-11-13)
//
// A LOCAL NOTE in the conversation, drawn here: not a model turn, never written to the ledger, as
// Rich's one offer of dictation was before it (round 19, state 4). That offer sat under his
// greeting on the first screen beside the welcome card, two offers at once, each with its own Not
// now; it is gone, and the first screen makes one offer. This note comes instead, once per install:
//   - after Rich says he is reading up: the onboarding of the company on screen has his first
//     checkpoint saved (`onboarding_view` says `partial`) and no turn is running. It sits after
//     the turn it followed, so his later messages come below it;
//   - after Not now to onboarding: under the receipt and his greeting, so a user who skips
//     onboarding still learns what came with Rich.
// `offered` in `<data dir>/dictation.json` is recorded the moment it is drawn
// (`dictation_offer_shown`, the record the dictation offer used), so a relaunch never shows it
// again and an install that already had that offer is not offered again. Off entirely until
// dictation is there (`dictation_offer`'s `ready`). The card is `suite-tools.js`'s; RichScribe is
// turned on in the card itself (`window.RichDictation.card`, dictation.js).
// ---------------------------------------------------------------------------------------

/// The conversation dictation opens once set up (`dictation_offer.rs` FEATURE_TITLE).
const DICTATION_FEATURE_TITLE = "RichScribe feature";
/// The same conversation as an install made it before the feature was named RichScribe (the CEO,
/// 2026-10-19): its stored title is matched, never drawn by this code.
const DICTATION_FEATURE_TITLE_BEFORE = "Dictation feature"; // richscribe-exempt: a stored conversation title, matched only

/// The note: null (not made), or `{thread, afterTurn, declined, node}`. `thread` is null for a
/// note made on the first screen, before his first conversation (Not now comes there), until his
/// first message there makes one;
/// `afterTurn` is the turn it followed, null for a note made before any turn. `node` is built once
/// and kept, so what he opened in the card stays open while the conversation is drawn again.
let toolsNote = null;
let toolsNoteAsking = false;
/// Set once the backend has said the note can never come in this install (made already, or
/// dictation is not there), so a turn that ends asks nothing more.
let toolsNoteSettled = false;

/// The note after Not now, due while this Mac could not yet turn speech into words:
/// `{thread, entity}`, where it belongs (the first screen of `entity` while `thread` is null; the
/// conversation his first message there made once it is set, by `send`). It is made once voice is
/// ready (`refreshVoiceReadiness`), wherever he is by then, and drawn where it belongs.
let toolsNoteWaitsForVoice = null;

/// Offer the note if it is due and was never made. `declined`: after Not now to onboarding;
/// `pending`: that note, made now for where it belongs (`toolsNoteWaitsForVoice`).
/// Only once voice is ready, as the dictation offer before it: the card says RichScribe can be
/// turned on, and Start lets a first install through while the speech model still downloads.
async function maybeOfferTools(declined, pending) {
  if (toolsNote || toolsNoteSettled || toolsNoteAsking) return;
  if (!pending && mainView !== "conversation") return;
  const here = { thread: activeThreadId || null, entity: draftEntityId || (activeContext && activeContext.entity_id) || null };
  if (!voiceAvailable) {
    if (declined && !toolsNoteWaitsForVoice) toolsNoteWaitsForVoice = pending || here;
    return;
  }
  const where = pending || here;
  const thread = where.thread;
  toolsNoteAsking = true;
  try {
    if (!declined) {
      if (!thread || anyLiveTurn()) return;
      const view = await invokeQuiet("onboarding_view");
      const entityId = activeContext && activeContext.entity_id;
      if (!view || view.state !== "partial" || (view.entityId && entityId && view.entityId !== entityId)) return;
    }
    const offer = await invokeQuiet("dictation_offer");
    if (offer && (!offer.ready || offer.offered)) toolsNoteSettled = true;
    if (!offer || !offer.ready || offer.offered || toolsNote) return;
    if (!pending && thread !== (activeThreadId || null)) return;
    if (!declined && anyLiveTurn()) return;
    const order = timelineModel.turnOrder;
    toolsNote = {
      thread,
      entity: where.entity,
      afterTurn: !declined && order.length ? order[order.length - 1] : null,
      declined: !!declined,
      node: null,
    };
    invokeQuiet("dictation_offer_shown");
  } finally {
    toolsNoteAsking = false;
  }
  if (!declined) followBottom = true;
  scheduleRender();
}

/// The note, placed after the turn it followed (`flushRender` rebuilds the list around it).
function renderToolsNote() {
  if (!toolsNote || !window.RichSuiteTools) return;
  // Made before any conversation (Not now on the first screen): it is drawn on that screen, and
  // the conversation his first message there makes takes it (`send`), never one he opens.
  if ((toolsNote.thread || null) !== (activeThreadId || null)) return;
  if (!toolsNote.thread && toolsNote.entity && toolsNote.entity !== (draftEntityId || (activeContext && activeContext.entity_id))) return;
  if (!toolsNote.node) toolsNote.node = window.RichSuiteTools.note(toolsNote.declined, !sessionAvatarShown);
  const node = toolsNote.node;
  const after = toolsNote.afterTurn
    ? messagesEl.querySelector('.tl-turn[data-turn-id="' + CSS.escape(toolsNote.afterTurn) + '"]')
    : null;
  const first = toolsNote.afterTurn ? null : messagesEl.querySelector(".tl-turn");
  if (after) after.after(node);
  else if (first) first.before(node);
  else messagesEl.appendChild(node);
}

/// ROUND 70, STEP 8: "Or just say it: press F5 and talk." above the message box, when Rich has
/// come back by himself (the last turn on screen is his, with no message of the user's, and it is
/// done) in a conversation whose company's onboarding is still open, and RichScribe works.
let voiceHintWanted = false;
let voiceHintRead = 0;
async function paintVoiceHint() {
  if (deferWhilePressed(voiceHintEl, paintVoiceHint)) return;
  if (!window.RichSuiteTools) return;
  const ticket = ++voiceHintRead;
  let want = false;
  if (mainView === "conversation" && activeThreadId && !anyLiveTurn()) {
    const order = timelineModel.turnOrder;
    const last = order.length ? order[order.length - 1] : null;
    const items = [...timelineModel.items.values()].filter((i) => i.turnId === last);
    if (last && items.some((i) => i.kind === "rich_message") && !items.some((i) => i.kind === "user_message")) {
      const view = await invokeQuiet("onboarding_view");
      if (ticket !== voiceHintRead) return;
      const entityId = activeContext && activeContext.entity_id;
      want = !!view && view.state === "partial" && !(view.entityId && entityId && view.entityId !== entityId);
    }
  }
  if (ticket !== voiceHintRead) return;
  voiceHintWanted = want;
  window.RichSuiteTools.paintHint(voiceHintEl, want);
}
window.addEventListener("richos:dictation-state", () => {
  if (window.RichSuiteTools) window.RichSuiteTools.paintHint(voiceHintEl, voiceHintWanted);
});

/// **DICTATION WAS JUST SET UP** (`dictation.js` says so when a turn-on that worked settles, after
/// he picked his key): the app opens the "RichScribe feature" conversation under his company,
/// once, with Rich's message naming the key he picked, and the rail shows it.
window.addEventListener("richos:dictation-set-up", async () => {
  await createDictationFeature();
});

/// Set when the conversation could not be made: dictation was set up before his first company
/// (the app refuses a conversation under no company), so it is made once he chooses or adds
/// one (`chooseCompany`, `addCompany`; second review rv-20261013T204926Z).
let dictationFeatureOwed = false;
async function createDictationFeature() {
  let threadId;
  try {
    threadId = await Bridge.invoke("dictation_feature_thread", { create: true });
  } catch (_e) {
    dictationFeatureOwed = true;
    return;
  }
  dictationFeatureOwed = false;
  await showDictationFeature(threadId);
}

/// **HE PICKED ANOTHER KEY**: the "RichScribe feature" message, if there is one, is replaced so it
/// names the new key (the CEO: "make sure the correct key is actually within that message").
/// A key change alone never opens the conversation.
window.addEventListener("richos:dictation-key-changed", async () => {
  await showDictationFeature(await invokeQuiet("dictation_feature_thread", { create: false }));
});

/// The conversation was opened or its message replaced: the rail lists it, and if it is the one
/// on screen it is drawn again.
async function showDictationFeature(threadId) {
  if (!threadId) return;
  await refreshNavigation();
  if (threadId === activeThreadId) await loadTimeline();
}

/// The reload path. Fails closed exactly like `get_messages` did: an unbound thread refuses
/// rather than returning an empty conversation, and the calm §21 screen takes over.
///
/// TWO COMMANDS, ONE MODEL. With techy mode off this is `get_timeline`, byte for byte what
/// it always was. With techy mode on for this thread it is `get_machinery`, whose payload
/// wraps the SAME timeline projected at `ViewMode::Technical` — same items, same ids, same
/// `(turn, slot, sequence)` order — plus the state line. The renderer is not told which one
/// it got; it draws a technical row for any item that carries `detail`, and only the
/// technical view supplies one (§3.3: the calm view is untouched because it cannot match).
async function loadTimeline() {
  const loadedModel = timelineModel;
  const loadedThread = activeThreadId;
  if (!loadedThread) return;
  const loadedEpoch = threadViewEpoch;
  const techy = techyOn();
  // THE VIEW IT ASKED FOR IS PART OF WHAT MAKES A REPLY CURRENT. A reload that asked for the
  // technical view while it was being switched off (a turn ending during `confirmTechyScope`'s
  // write, which bumps the epoch BEFORE the write lands) could otherwise answer after the
  // switch-off reload and put machinery rows back on screen with the view off (review
  // rv-20261021T195352Z-f24b36ae-2380; techy-race.js). The same holds the other way round.
  const stale = () => loadedModel !== timelineModel || loadedThread !== activeThreadId ||
    loadedEpoch !== threadViewEpoch || techy !== techyOn();
  let snapshot;
  try {
    if (techy) {
      const machinery = await Bridge.invoke("get_machinery", { threadId: activeThreadId });
      if (stale()) return;
      renderTechyState(machinery);
      renderBetweenTurns(machinery);
      snapshot = machinery.timeline;
    } else {
      renderTechyState(null);
      // §1.5's lane is techy-mode-only. `null` HIDES the section and EMPTIES its rows —
      // both, because `hidden` alone would leave the previous thread's rows sitting in the
      // document, one CSS mistake from being readable. The heading and lede are static
      // markup and stay where they are; `hidden` is what keeps them out of `innerText`,
      // which is what §3.3's "no affordance at all when off" is measured on (techy.js 18).
      renderBetweenTurns(null);
      snapshot = await Bridge.invoke("get_timeline", { threadId: activeThreadId });
    }
  } catch (e) {
    if (stale()) return;
    const msg = String(e);
    // The mock harness leaves some commands unwired; a genuine scope refusal is a different
    // statement and gets the §21 screen.
    window.RichTimeline.applySnapshot(timelineModel, { items: [] });
    // The read failed, so there is nothing to say about the lane. Emptied rather than left
    // showing the PREVIOUS thread's rows, which would be the worst of the three states: a
    // section that looks answered and is answering about somewhere else.
    renderBetweenTurns(null);
    if (msg.startsWith("mock: no such command")) {
      scheduleRender();
      return;
    }
    showUnboundView(threadRow(activeThreadId), msg);
    return;
  }
  if (stale()) return;
  // A snapshot can arrive after Send but before its acceptance event. Keep those
  // existing optimistic items until the ordinary queued event adopts them.
  const submitted = [...pendingSends.entries()].filter(([id, request]) =>
    request.model === timelineModel && !request.turnId && timelineModel.items.get(id)?.pending
  ).map(([id]) => [id, timelineModel.items.get(id)]);
  window.RichTimeline.applySnapshot(timelineModel, snapshot);
  for (const [id, item] of submitted) {
    timelineModel.items.set(id, item);
    timelineModel.pendingUser.push(id);
  }
  timelineModel.cacheEpoch = threadViewEpoch;
  rememberThreadView();
  reviveLiveTurns();
  scheduleRender();
}

// ---------------------------------------------------------------------------------------
// Sending
// ---------------------------------------------------------------------------------------
// Correlate an invocation with the accepted turn, rather than any live turn on screen.
const pendingSends = new Map();

function visiblePendingSend() {
  return [...pendingSends.values()].find((request) => !request.turnId &&
    (request.model === timelineModel || request.threadId && request.threadId === activeThreadId))
    || launchSendsHeld[0];
}

async function createComposerChat(entityId, title, activationRevision) {
  let id;
  try {
    creatingChats++;
    id = await Bridge.invoke("create_thread_in", {
      entityId,
      title,
      // A later switch must win even if create acquires the native lock last.
      activationRevision,
    });
  } catch (_) {
    // No verified destination. Never fall back to the active company.
  } finally {
    creatingChats--;
  }
  if (id) await refreshNavigation();
  const row = id && threadRow(id);
  return row?.entity_id === entityId ? row : null;
}

// Only the company the picker returned (including its sole-company shortcut) or
// an explicit New chat action can start this chat. Keep the launch composer
// alive throughout creation so another Return joins the same ordered queue.
async function startLaunchChat(entityId, activationRevision) {
  const first = launchSendsHeld[0];
  const creation = { entityId, held: launchSendsHeld };
  launchCreating = creation;
  launchSendStatus = "creating chat";
  const row = await createComposerChat(entityId, provisionalTitle(first.text || first.files.names[0]), activationRevision);
  const id = row?.id;
  if (creation !== launchCreating) {
    // The company was chosen before the user left. Only the verified new
    // thread may receive this batch, independent of the current composer.
    if (!row) {
      const key = ENTITY_DRAFT_PREFIX + entityId;
      for (const held of creation.held.slice().reverse()) {
        if (held.files) window.RichAttachments.move(held.files.key, key);
        if (!held.pressed && held.text) restoreUnsentText(held.text, key, held.capture);
      }
      launchSendStatus = "returned to composer";
      const line = "Your messages were not sent. Open New chat in " + entityLabel(entityId) + " to try again.";
      // Finishing a switch clears the composer's line.
      if (mainView === "opening" || sendBlockedReason) window.RichSettings.toast(line);
      else {
        composerBlockedEl.textContent = line;
        composerBlockedEl.hidden = false;
      }
      return false;
    }
    const model = window.RichTimeline.createModel();
    window.RichTimeline.bind(model, entityId, id, row.binding_revision);
    const recovery = { notified: false };
    const results = await Promise.all(creation.held.map(held => dispatchSend(model, id, held, true, recovery)));
    return results[0];
  }
  launchCreating = null;
  if (row) {
    if (toolsNote && !toolsNote.thread && toolsNote.entity === entityId) toolsNote.thread = id;
    if (toolsNoteWaitsForVoice && !toolsNoteWaitsForVoice.thread && toolsNoteWaitsForVoice.entity === entityId) toolsNoteWaitsForVoice.thread = id;
    await openThread(id);
    return first.result;
  }
  cancelLaunchSends();
  showEntityView(entityId, "new");
  composerBlockedEl.textContent = first.pressed
    ? "I couldn't start that thread just now. Press " + first.pressed + " to try again."
    : "I couldn't start that thread just now. Your words are still in the box below. Press Send to try again.";
  composerBlockedEl.hidden = false;
  return false;
}

// Leave the submitted batch with its creation. Park only the words and
// files still in the box, then give the next composer an independent queue.
function parkLaunchDraft() {
  const key = ENTITY_DRAFT_PREFIX + launchCreating.entityId;
  launchCreating = null;
  launchSendsHeld = [];
  stashThreadViewState(key);
}

function cancelLaunchSends() {
  if (!launchSendsHeld.length) return;
  const held = launchSendsHeld;
  launchSendsHeld = [];
  launchCreating = null;
  launchSendStatus = "returned to composer";
  for (const h of held) {
    window.RichTimeline.dropPendingUserMessage(timelineModel, h.id);
    if (h.files) window.RichAttachments.move(h.files.key, LAUNCH_TRAY);
  }
  inputEl.value = [...held.filter(h => !h.pressed).map(h => h.text), inputEl.value].filter(Boolean).join("\n\n");
  autoGrow();
  startOrStopWaitTimer();
  renderWaitBand();
  inputEl.focus({ preventScroll: true });
  composerBlockedEl.textContent = sendBlockedReason || "Canceled. Nothing was sent.";
  composerBlockedEl.hidden = false;
  scheduleRender();
}

function restoreUnsentText(text, threadId, capture, recovery) {
  const current = threadId === draftAuthorshipKey();
  const draft = current ? inputEl.value : drafts.get(threadId) || "";
  const words = capture || { authoredBytes: utf8Length(text) };
  const kept = authoredDraftCapture(threadId, draft);
  // A refusal releases the next Send in line. Save each immediately, even
  // if a later turn runs for minutes. Keep their order in the new chat.
  const captured = recovery && draft
    ? window.RichAuthored.join(draft, kept, text, words, true)
    : window.RichAuthored.join(text, words, draft, kept);
  const restored = captured.text;
  if (threadId) { drafts.set(threadId, restored); authoredDrafts.set(threadId, captured); }
  if (current) {
    inputEl.value = restored;
    autoGrow();
  }
  parkViewStateNow();
}

/// True while `commit_attachments` runs, so a second Send in that gap is not a second message.
let foldingAttachments = false;

/// **Put the composer's files into the conversation and return the words Rich receives**, or
/// `null` when they could not be, having said why on the tray's line. A file the desk no longer
/// holds is taken off the tray by name and NOTHING is committed (the Rust side moves all or
/// none), so no message ever leaves with part of its files.
async function foldAttachments(text, threadId, files, capture, queued = false) {
  if (!queued) foldingAttachments = true;
  try {
    // Normally one draft. Canceling several queued sends can return files
    // from independent staging folders to the same composer.
    const order = [];
    for (const draftId of files.drafts) {
      const answer = await Bridge.invoke("commit_attachments", {
        threadId, draftId, text,
        attachments: files.attachments.filter(i => i.draftId === draftId).map(({ id, sha256 }) => ({ id, sha256 })),
        authorship: capture,
      });
      if (answer && Array.isArray(answer.missing) && answer.missing.length) {
        window.RichAttachments.forget(files.key, answer.missing);
        return null;
      }
      for (const file of answer.files) {
        order.push(files.attachments.findIndex(a => a.draftId === draftId && a.id === file.id));
      }
      window.RichAttachments.sent(files.key, draftId);
      text = answer.text;
      capture = window.RichAuthored.capture(text, window.RichAuthored.ranges(text, answer));
      rememberAuthoredDraft(threadId, text, capture);
      // A retry after cancel can span several folders. If a later one fails,
      // the draft must retain the references already committed.
      if (files.drafts.length > 1) files.committed = { text, capture };
    }
    files.tray.order = order;
    return { text, capture };
  } catch (e) {
    window.RichAttachments.note(
      typeof e === "string" && e.trim()
        ? e.trim()
        : "RichOS couldn't attach your files just now. They are still attached; press Send to try again."
    );
    return null;
  } finally {
    if (!queued) foldingAttachments = false;
  }
}

///
/// `opts.pressed` — the label of a button he pressed, when the app is sending these words
/// for him ("Start the questions"). They are NOT his words, so nothing shows them in his name
/// (product hunt 2026-10-15, finding 14): no bubble, no steering row, never put back in his
/// box, and `send_message` records them `pressed`. Returns `false` when such a send was
/// refused, so the button's owner can offer it again.
async function send(explicitText, opts) {
  const pressed = opts && opts.pressed ? String(opts.pressed) : null;
  // The destination is bound before navigation awaits anything. Send directly to its
  // durable inbox even while its saved timeline is loading.
  // One Send at a time while files are being filed into the conversation: a second Return in
  // that gap would otherwise send the same words twice, once with the files and once without.
  if (foldingAttachments) return;
  // Start/Resume sends its own acceptance without silently submitting or deleting a draft.
  const preserveDraft = typeof explicitText === "string";
  let text = preserveDraft ? explicitText.trim() : inputEl.value.trim();
  let capture = preserveDraft ? { authoredBytes: utf8Length(text) } : authoredDraftCapture(draftAuthorshipKey(), text);
  // FILES HE DROPPED OR PASTED (CEO §86). Never on a Start/Resume send, which is not his
  // composer's content.
  const files = preserveDraft || !window.RichAttachments ? null : window.RichAttachments.forSend();
  if (!text && !files) return;
  if (files && files.busy) {
    window.RichAttachments.note(window.RichAttachments.STILL_ADDING);
    return;
  }
  // §21 "Entity binding failure": BLOCK SEND and state why. Never quietly file the CEO's
  // words somewhere Rich guessed.
  if (sendBlockedReason) {
    composerBlockedEl.textContent = sendBlockedReason;
    composerBlockedEl.hidden = false;
    return;
  }
  // A new company chat and a cold launch both have a composer before
  // they have a thread. Use one queue until a verified ID takes ownership.
  if (!activeThreadId) {
    if (!draftEntityId && (preserveDraft || mainView !== "conversation")) return false;
    const company = draftEntityId;
    if (company) {
      // Start and Resume submit their own text. Keep any existing company
      // draft alongside its files when the temporary composer takes over.
      const key = ENTITY_DRAFT_PREFIX + company;
      if (preserveDraft) {
        drafts.set(key, inputEl.value);
        inputEl.value = "";
      } else drafts.delete(key);
      timelineModel = window.RichTimeline.createModel();
      showConversationView();
    }
    const at = Date.now();
    const id = pressed ? "pressed:" + at : window.RichTimeline.addPendingUserMessage(timelineModel, text, at, files?.tray);
    if (files) {
      window.RichAttachments.move(files.key, id);
      files.key = id;
    }
    launchSendsHeld.push({ text, files, capture, startedAt: at, id, pressed });
    if (!launchCreating) launchSendStatus = "waiting for startup";
    composerBlockedEl.hidden = true;
    startOrStopWaitTimer();
    renderWaitBand();
    if (!preserveDraft) inputEl.value = "";
    autoGrow();
    followBottom = true;
    scheduleRender();
    if (company) {
      parkViewStateNow();
      return startLaunchChat(company, draftActivationRevision);
    }
    if (launchLanded && !launchCreating && entityPickerEl.hidden) startNewThreadFlow();
    return;
  }
  // THE FILES GO INTO THE CONVERSATION'S FOLDER BEFORE THE WORDS LEAVE THE BOX, so a refusal
  // leaves both where he put them. What Rich receives is the phone's shape: his words, then
  // one line per file with its path, type and size (`describe_from` in Rust).
  if (files) {
    const foldThread = activeThreadId;
    const folded = await foldAttachments(text, foldThread, files, capture);
    if (folded === null) {
      if (files.committed) {
        if (activeThreadId === foldThread) {
          inputEl.value = files.committed.text;
          autoGrow();
        } else drafts.set(foldThread, files.committed.text);
      }
      return;
    }
    capture = folded.capture;
    if (activeThreadId !== foldThread || (mainView !== "conversation" && mainView !== "opening")) {
      // He moved in the milliseconds the files took. They are filed under the thread he sent
      // from, so the message stays with it, as its draft, ready to send.
      drafts.set(foldThread, folded.text);
      parkViewStateNow();
      return;
    }
    text = folded.text;
  }
  if (!preserveDraft) inputEl.value = "";
  // The box is empty again: Talk to Rich glides back up into the placeholder (round 51).
  placeTalk(true);
  autoGrow();
  // THE SENT WORDS STOP BEING A DRAFT, on disk as well as in the box. Without this the
  // parked copy outlives the send and a crash would put a sentence he has already sent back
  // into his composer — the one restore that would be worse than no restore at all.
  if (activeThreadId && !preserveDraft) {
    drafts.delete(activeThreadId);
    clearVoiceDraftLine();
  }
  parkViewStateNow();

  return dispatchSend(timelineModel, activeThreadId, { text, capture, pressed, files }, false);
}

// Launch can also reopen an existing chat. Use its current rail title.
function refusedSendNotice(threadId) {
  const title = threadRow(threadId)?.display_title?.trim();
  return title
    ? `Your message was not sent. Return to “${title}” and press Send to try again.`
    : "Your message was not sent. Return to that chat and press Send to try again.";
}

// Both the visible conversation and a creation left in the background
// use the same file commit, acceptance order and rejection handling.
async function dispatchSend(sentModel, sentThreadId, { text, capture, pressed, files }, queued, recovery) {
  // §25: "The submitted message renders immediately on the right in a quiet highlighted
  // surface." It carries a synthetic id until `rich://turn-status` names the turn, then it
  // is RE-KEYED onto `{turnId}:user` — the same id the ledger derives — so the CEO's one
  // sentence is never drawn twice.
  const pendingId = pressed
    ? "pressed:" + Date.now()
    : window.RichTimeline.addPendingUserMessage(sentModel, text, Date.now(), files?.tray);
  const request = { model: sentModel, threadId: sentThreadId, turnId: null, startedAt: Date.now(), pressed: !!pressed };
  pendingSends.set(pendingId, request);
  startOrStopWaitTimer();
  renderWaitBand();
  if (timelineModel === sentModel) {
    followBottom = true;
    scheduleRender();
  }
  // A pressed button's turn that was accepted and then FAILED (an expired sign-in, say) has no
  // message of his, so its failure card offers no retry: `false` tells the button's owner to
  // offer the button again (handover review of 742df82c1). His box stays empty either way.
  const pressedTurnFailed = () => {
    const turn = pressed && request.turnId ? sentModel.turns.get(request.turnId) : null;
    return !!turn && turn.status === "failed";
  };

  // A HELD SEND, OR ANY SEND WHILE ONE IS STILL IN LINE, waits here for Rich to accept the one
  // ahead of it (see `sendLine`). Nothing else waits: with the line empty this is skipped.
  let leaveLine = null;
  if (queued || sendLine) {
    const ahead = sendLine;
    let release;
    const place = new Promise((resolve) => (release = resolve));
    sendLine = place;
    leaveLine = () => {
      if (sendWaitingForAcceptance && sendWaitingForAcceptance.leave === leaveLine) sendWaitingForAcceptance = null;
      if (sendLine === place) sendLine = null;
      release();
    };
    if (ahead) await ahead;
  }

  try {
    // Reserve the position before committing files. A later text-only Send
    // must not overtake this one while the desk moves its files.
    if (queued && files) {
      const folded = await foldAttachments(text, sentThreadId, files, capture, true);
      if (!folded) {
        launchSendStatus = "file unavailable";
        window.RichAttachments.move(files.key, sentThreadId);
        window.RichTimeline.dropPendingUserMessage(sentModel, pendingId);
        if (files.committed) ({ text, capture } = files.committed);
        if (text) restoreUnsentText(text, sentThreadId, capture, recovery);
        scheduleRender();
        return;
      }
      ({ text, capture } = folded);
      const item = sentModel.items.get(pendingId);
      if (item) item.text = text;
    }
    if (queued) launchSendStatus = "sending";
    if (leaveLine) sendWaitingForAcceptance = { threadId: sentThreadId, leave: leaveLine };
    const message = pressed ? { text, threadId: sentThreadId, pressed: true } : { text, threadId: sentThreadId, authorship: capture };
    if (queued && activeThreadId !== sentThreadId) message.background = true;
    await Bridge.invoke("send_message", message);
    if (queued) launchSendStatus = "sent";
    if (authoredDrafts.get(sentThreadId)?.text === text) authoredDrafts.delete(sentThreadId);
    if (pressedTurnFailed()) return false;
  } catch (e) {
    // A terminal event already explains this attempt. If the command rejected without
    // one, end only this invocation's local live state. A queued turn is not proof that
    // the operation survived its rejection, nor is another thread's live turn relevant.
    if (queued) launchSendStatus = request.turnId ? "accepted" : "send refused";
    if (request.turnId) {
      const turn = sentModel.turns.get(request.turnId);
      if (turn && !turn.live) return pressedTurnFailed() ? false : undefined;
      window.RichTimeline.markSendRejected(sentModel, request.turnId);
      sessionLiveTurns.delete(request.turnId);
      waitHistory.delete(request.turnId);
      if (timelineModel === sentModel) {
        syncWaitBand({ turnId: request.turnId, status: "failed" });
        syncComposerMode();
        scheduleRender();
        announce("Rich stopped before finishing.");
      }
      return pressedTurnFailed() ? false : undefined;
    }
    window.RichTimeline.dropPendingUserMessage(sentModel, pendingId);
    if (pressed) {
      // Not his words, so they never go into his box (finding 14). What refused is said, and
      // the button he pressed is offered again by its owner (`send` returns false).
      if (timelineModel === sentModel) {
        const reason = typeof e === "string" && e.trim() ? e.trim().replace(/\s*$/, "") : null;
        // The setting up is asked of the disk and offered again, exactly as for a typed
        // message below: without it, pressing the button again could never get past setup.
        const setupNow = await refreshSetup();
        const setupPending = !!(setupNow && setupNow.ask && setupNow.ask.items.length);
        window.RichTimeline.addLocalNotice(
          timelineModel,
          (reason || "I couldn't get that to my desk just now and nothing is running.") +
            (setupPending
              ? " Press " + pressed + " again when the setting up is done."
              : " Press " + pressed + " when you want me to try again."),
          Date.now()
        );
        syncComposerMode();
        scheduleRender();
        if (setupPending) maybeAskAboutSetup();
      }
      return false;
    }
    restoreUnsentText(text, sentThreadId, capture, recovery);
    if (timelineModel !== sentModel) {
      if (queued && !recovery?.notified) {
        if (recovery) recovery.notified = true;
        window.RichSettings.toast(refusedSendNotice(sentThreadId));
      }
      return;
    }

    // WHAT THIS USED TO DO, AND WHY IT WAS THE WORST STATE IN THE APP. It said
    // "Something went sideways on my end — one moment, I'll sort it." and then left the
    // optimistic bubble on screen. Two lies in one row: nothing was going to sort it (no
    // turn exists, so no retry, no timer, no event will ever fire for this attempt), and
    // the bubble sat there looking exactly like a message that had gone. The CEO's only
    // correct move — send it again — was the one thing neither the copy nor the screen
    // offered, and his words were no longer in the box to send.
    //
    // So the bubble is WITHDRAWN, the words go back where he can see and edit them, and
    // the sentence names the control: Send. This is the same shape `steer()` below has
    // used since §9.2 landed; there is no reason the two paths should differ.
    //
    // THE BACKEND'S OWN SENTENCE IS KEPT WHERE THERE IS ONE, and kept FIRST. `send_message`
    // has exactly one authored refusal today — "I'm not connected to my thinking right now"
    // (main.rs:199) — and it is a different statement from a generic failure, with a
    // different thing for the CEO to do about it. Swallowing it for one house sentence
    // would delete the only diagnosis the app has. What is added is the half it never
    // carried: what happened to his words, and which control sends them again.
    window.RichTimeline.dropPendingUserMessage(timelineModel, pendingId);
    const reason = typeof e === "string" && e.trim() ? e.trim().replace(/\s*$/, "") : null;
    // IS THE SETTING UP THE REASON? Asked of the disk, at the moment it is acted on — the
    // same discipline `send_message`'s own gate follows, and for the same reason: this answer
    // changes inside a session the moment `run_setup` finishes.
    //
    // WHY THE WINDOW ASKS AT ALL, rather than matching the sentence it was handed. A refusal
    // is a string; matching on its text is a second copy of a decision the backend already
    // made, and the two would drift the first time a word changed. `setup_status` is the same
    // question `init` asks at boot, so there is one answer and one place it comes from.
    const setupNow = await refreshSetup();
    const setupPending = !!(setupNow && setupNow.ask && setupNow.ask.items.length);
    window.RichTimeline.addLocalNotice(
      timelineModel,
      (reason || "I couldn't get that to my desk just now and nothing is running.") +
        (setupPending
          ? " Your words are back in the box below, word for word. They'll be there when the" +
            " setting up is done."
          : " Your words are back in the box below, word for word. Press Send when you want" +
            " me to try again."),
      Date.now()
    );
    syncComposerMode();
    scheduleRender();
    // THE OFFER, ACTUALLY ON SCREEN — and this line is what makes the backend's sentence
    // true rather than a claim. `setup_view::SETUP_INCOMPLETE_*` says "I've put the setting
    // up back on your screen: press Set it up"; a notice that named a sheet nobody reopened
    // would be the same defect as "quit and reopen" on a machine with no engine, one layer
    // up. `#setup-go` is the control the affordance rule requires that sentence to name.
    //
    // WHY THIS STATE IS REACHABLE AT ALL after the backdrop no longer dismisses the sheet:
    // "Not now" is a real answer and he is entitled to give it. Deferring the setting up and
    // then trying to send is a legitimate path, not a mistake — so it gets an offer rather
    // than a refusal, every time, for as long as the pieces are missing.
    if (setupPending) maybeAskAboutSetup();
  } finally {
    // Accepted or not, this call is over, so the next send in line may go.
    if (leaveLine) leaveLine();
    pendingSends.delete(pendingId);
    startOrStopWaitTimer();
    renderWaitBand();
  }
}

/// §9.2 — the CEO added words while Rich was working.
///
/// WHAT THIS DOES AND DOES NOT DO, because the difference is the whole honesty of the
/// feature. §25 asks that "a steering message joins the active turn in durable order".
/// What actually happens: the words are fsync'd to the intake log before this call returns,
/// they are ordered by that log, and they reach Rich at the next turn boundary. They do NOT
/// join the running turn — the agent runs one turn at a time, and the continuity
/// design's turn-boundary controller is queue-not-interrupt by construction (§3.1).
///
/// So the UI never implies the message landed mid-thought. The bubble goes up with the
/// §9.2 cue and nothing else is claimed: no "Rich is reading this", no re-ordering of the
/// running turn's rows.
/// §9.3 — stop.
///
/// The command persists the request and then interrupts, in that order, and does not answer
/// until the request is on disk. So setting `stopping` from its RETURN is a statement of
/// durable fact, not an optimistic guess: by then "you asked me to stop" is true whatever
/// happens next. The authoritative terminal arrives as `rich://turn-status: stopped`.
///
/// `stopped: false` means nothing was running. Nothing is said and nothing changes — a
/// button that announces it did something when it did not is worse than one that stays
/// quiet.
async function stopTurn() {
  if (stopBtn.disabled) return;
  stopBtn.disabled = true;
  const stoppedOpening = openingThread;
  const stoppedModel = stoppedOpening ? stoppedOpening.previousModel : timelineModel;
  try {
    if (!stoppedModel.threadId) return;
    // The backend owns native admission, including folded inputs. Rows do not select it.
    const report = await Bridge.invoke("stop_turn", { expectedThreadId: stoppedModel.threadId });
    if (!report || !report.stopped) return;
    if (openingThread === stoppedOpening && stoppedOpening) openingThread.stopError = null;
    if (window.RichTimeline.markStopping(stoppedModel, report.turnId)) scheduleRender();
    markWaitStopping(report.turnId);
    announce("Stopping.");
    // REPORTED, NOT HIDDEN. The request is durable and the turn will be recorded as
    // stopped either way, but nothing was there to interrupt it — so the work may still run
    // to its natural end, and saying "stopped" flatly would be a claim about the lease that
    // this app cannot make.
    if (report.reachedLease === false) {
      window.RichTimeline.addLocalNotice(
        stoppedModel,
        "I've noted that you stopped this. I couldn't interrupt the work already in flight, " +
          "so it may finish on its own, but nothing new will start.",
        Date.now()
      );
      scheduleRender();
    }
  } catch (e) {
    if (openingThread === stoppedOpening && stoppedOpening) {
      openingThread.stopError = openingThread.previousModel.threadId === openingThread.threadId
        ? "I couldn't stop this conversation. Press Stop again."
        : "I couldn't stop the previous conversation. Press Stop again.";
      renderWaitBand();
      announce(openingThread.stopError);
    }
    // NAMES THE CONTROL. The old sentence stopped at "so I haven't acted on it" — true,
    // and it left the CEO with a fact and no instruction while the button that would fix
    // it sat three inches below, unmentioned. `syncComposerMode()` in the `finally` below
    // re-enables Stop before this is read, and Stop is visible for as long as the turn is
    // live, so the sentence names something that is on screen at the moment it is read.
    window.RichTimeline.addLocalNotice(
      stoppedModel,
      typeof e === "string"
        ? e + " Press Stop again and I'll have another go."
        : "I couldn't record that stop, so I haven't acted on it. Press Stop again and I'll have another go.",
      Date.now()
    );
    scheduleRender();
  } finally {
    syncComposerMode();
  }
}

function anyLiveTurn() {
  for (const t of timelineModel.turns.values()) if (t.live) return true;
  return false;
}

function anyStoppingTurn() {
  for (const t of timelineModel.turns.values()) if (t.status === "stopping") return true;
  return false;
}

/// §9.1 vs §9.2 — the composer has two modes and this is the only place that decides which.
///
/// Idle:     placeholder "Talk to Rich…", send visible, no stop.
/// Working:  placeholder "Add context or steer Rich…", and per §9.2 "a stop button replaces
///           or sits beside send when the composer is empty" — empty composer shows stop in
///           place of send, a composer with words in it shows both, so the CEO never has to
///           choose between sending what he typed and stopping.
/// Stopping: §11 says "Composer disabled briefly". Only the CONTROLS are disabled; the text
///           field stays editable, because taking the keyboard away mid-sentence would lose
///           whatever he was in the middle of typing.
function syncComposerMode() {
  if (deferWhilePressed(composerEl, syncComposerMode)) return;
  syncComposerModeControls();
  syncComposerShell(false);
}

function syncComposerModeControls() {
  if (mainView === "opening" && openingThread) {
    const turns = [...openingThread.previousModel.turns.values()];
    const working = turns.some(t => t.live);
    const stopping = turns.some(t => t.live && t.status === "stopping");
    inputEl.placeholder = idlePlaceholder;
    stopBtn.hidden = !working;
    stopBtn.disabled = stopping;
    sendBtn.hidden = false;
    sendBtn.disabled = false;
    el("composer-row").dataset.mode = "opening";
    return;
  }
  if (mainView !== "conversation" || sendBlockedReason) {
    stopBtn.hidden = true;
    sendBtn.hidden = false;
    return;
  }
  const working = anyLiveTurn();
  const stopping = anyStoppingTurn();
  // A file on the composer is something to send, with or without words.
  const empty =
    inputEl.value.trim().length === 0 && !(window.RichAttachments && window.RichAttachments.hasItems());

  inputEl.placeholder = working ? "Add context or steer Rich…" : idlePlaceholder;

  stopBtn.hidden = !working;
  stopBtn.disabled = stopping;
  sendBtn.hidden = working && empty;
  sendBtn.disabled = stopping;
  el("composer-row").dataset.mode = stopping ? "stopping" : working ? "working" : "idle";
}

// ---------------------------------------------------------------------------------------
// THE WAITING STATE — what the CEO sees while a turn runs and nothing has come back
// (the first outside user's report, 2026-09-06)
// ---------------------------------------------------------------------------------------
//
// HIS WORDS: *"it takes a lot of time to get a reply, a lot of spinning wheels waiting …
// no interaction of feedback, so it looks like a crashed application."*
//
// MEASURED FIRST, WRITTEN SECOND. A 60-second turn was driven under WebKit against this
// renderer with `send_message` never returning and the spine's own `queued -> working`
// events on the wire; the driver, the frames and the frame-by-frame reading are committed
// at `docs/verification/waiting-state-2026-09-06/`. At 2s, 10s, 30s and 60s the only thing
// on the entire screen saying the app was alive was the timeline's duration row —
// `Working for 58s`, 14px, in the top-left corner of an otherwise empty 400px region — plus
// a 5px dot beside it. The four frames were otherwise identical.
//
// So the app was never silent by design. It was quiet in a place nobody was looking, and
// its one moving mark failed the 3:1 non-text floor for part of its cycle in dark mode and
// for ALL of it in light (`.tl-pulse`; the arithmetic is beside the fix in style.css).
//
// THE RULE THIS BAND IS BUILT ON: EVERY MOVING THING IN IT IS A FACT
// =================================================================
// The clock moves because time passes. The mark flashes because a signal arrived. Nothing
// loops on a timer pretending to be work — a spinner that keeps spinning after the process
// dies is precisely the lie that produced the report above, and this band is incapable of
// it: with no events arriving the mark goes STILL and the band starts counting the silence
// out loud.
//
// Three inputs, all observed rather than inferred:
//
//   1. `status` and `startedAt`, from `rich://turn-status` — which the spine emits from the
//      ledger's own transitions and reads back OUT of the ledger before emitting
//      (`spine.rs` `turn_status_event`), so the wire cannot report a span the ledger does
//      not hold.
//   2. THE LAST SIGNAL and its wall-clock instant. A "signal" is any §13 event the TIMELINE
//      ITSELF ACCEPTED for the thread on screen — the fence has already refused everything
//      else, so this can never count another thread's traffic as this turn's progress.
//   3. What that signal WAS. An activity row contributes the backend's own `summary`,
//      relayed verbatim and never composed here. Text contributes the fact that text is
//      arriving, and nothing beyond it.
//
// NO PERCENTAGE, NO STEP COUNT, NO ESTIMATE, NO INVENTED STEP NAME. There is no source for
// any of them — `docs/verification/acp-emission-probe-2026-08-28.md` §4-5 records the
// complete union of what the adapter emits, and nothing in it says how much of a turn is
// done. When the app does not know what is happening it says how long it has been waiting,
// which is true.
//
// THE LONGEST SILENCE HAS A NAME NOW, AND IT IS STILL INPUT 3
// ==========================================================
// A second cause of the report was measured on 2026-09-06: the child pauses mid-turn to
// compact its own context, for 38.1 to 62.0 seconds (16 boundaries), and the calm surface was
// told nothing at all — every `system` frame fell to `Visibility::Technical`. It is now an
// ordinary CEO activity row, authored in Rust and relayed here VERBATIM like every other one:
// *"Making room to keep going"* while it runs, *"Made room to keep going"* when it ends
// (`timeline.rs` `semantic_summary`, `docs/verification/compaction-notice-2026-09-06/`).
//
// Nothing in this file knows what a compaction is, and that is the point — the sentence
// arrives on `rich://activity-upserted` with a state and an instant, exactly as "Read the Q3
// board pack" does, so the rule above still holds without an exception written into it. It
// is named from the frame that ANNOUNCES it (`system/status: "compacting"`, 13ms into the
// turn) and never from the length of a silence.
//
// WHY THIS MANY SECONDS, AND WHERE THE NUMBER COMES FROM
// ======================================================
// `QUIET_AFTER_MS` is where the band stops describing the last thing it saw and starts
// naming the silence. Derived from the five committed real `claude-agent-acp` runs in
// `docs/verification/acp-emission-probe-2026-08-28/run{1..5}.raw.jsonl`, which carry an
// `atMs` on every inbound message. Gaps between consecutive inbound messages during the
// prompt phase, plus each run's `session/prompt` -> first-inbound gap, n=192:
//
//     p50 62ms   p90 894ms   p95 1119ms   p99 7090ms   max 20741ms
//     over 5s: 4     over 10s: 1     over 20s: 1
//
// A HEALTHY turn has therefore gone 20.7s with nothing observable arriving, and a threshold
// under that would call working quiet. It is a PRESENTATION threshold only: "Nothing new for
// 41s" is true at every value this constant could take, so no number here can make the band
// say something false — only something differently emphasized.
//
// Re-derive: `node docs/verification/waiting-state-2026-09-06/gaps.js`.
//
// RAISED 25000 -> 35000 ON 2026-09-06, AND THE SAMPLE ABOVE IS WHY IT HAD TO BE
// ============================================================================
// Those five runs are ACP-adapter runs of ordinary turns. They contain no compaction and no
// long tool call, so they could not see the one thing that decides this number: **the native
// wire has a 30-SECOND HEARTBEAT, and it has two of them.**
//
//   * `tool_progress`, while a tool call runs. Re-derived from the committed timings rather
//     than read off a comment (`docs/verification/native-claude-tool-status-2026-08-31/raw/`,
//     `*.timings.tsv`): run13 fires at 35.443s and 65.445s -> 30.002s; run16 at 32.962s and
//     62.963s -> 30.001s.
//   * `system/status: "compacting"`, while the child compacts its own context. Measured
//     2026-09-06 (`docs/verification/compaction-notice-2026-09-06/`): turn 3 at 5190ms and
//     35190ms, turn 4 at 52086ms and 82086ms — 30000ms exactly, twice.
//
// Both reach this band as accepted signals, so at 25000ms a perfectly healthy compaction or
// long tool call spent 5 seconds of every 30 in the ATTENTION tone saying "Nothing new for
// 25s", then snapped back when the heartbeat landed — an alarm twice a minute for work that
// was going fine, which is the same class of lie as a spinner that keeps spinning.
//
//     max known heartbeat interval 30002ms  ->  35000ms clears it by 4998ms (1.17x).
//     The previous pair was 20741ms -> 25000ms (4259ms, 1.21x), so the margin is the one
//     this band was already built with.
//
// WHAT IT COSTS, stated rather than buried: a genuinely hung turn is named 10 seconds later
// than before. It is named — the count is the same count and it never stops being true — and
// the elapsed clock beside the headline was ticking the whole time.
// ---------------------------------------------------------------------------------------

const QUIET_AFTER_MS = 35000;

// ---------------------------------------------------------------------------------------
// THE PACED BAR — a bar over a wait whose length nobody knows, and why it is not a lie
//
// The CEO asked, 2026-09-06, whether the compaction row could show a bar like the splash
// screen's. He was told a bar would have to fabricate progress, because the duration is
// unknown. He rejected that and specified the design himself:
//
//   *"It doesn't need to know. It just needs to move to almost full with the expected minimum
//    time and then stay at 'almost full' until all finished etc."*
//
// He is right, and the reason is worth stating because it is the whole honesty of the thing:
// THE BAR NEVER CLAIMS A COMPLETION IT DOES NOT HAVE. It climbs over the SHORTEST wait of its
// kind ever measured and then it stops. Reaching almost-full and holding is itself a true
// signal — this one is taking longer than the fastest case — where a bar that stalls mid-way
// looks broken and a bar that completes early lies.
//
// NOTHING IN THIS FILE KNOWS WHAT A COMPACTION IS, and that stays true. An activity row may
// arrive carrying `measuredMinMs`, the shortest wait of its kind ever measured
// (`machinery.rs` `COMPACTION_MEASURED_MIN_MS` = 38138 ms, re-derived there from 16 committed
// `compact_boundary` frames). A row that carries one gets a bar; a row that does not, does
// not. The band pieces together three observed things and invents none of them:
//
//   * WHERE IT STARTED — the row's own `startedAt`, which is the LEDGER's instant for the
//     frame that announced the wait, not this window's. So a bar drawn on a compaction the
//     window joined late is drawn where it truly is.
//   * HOW FAST — `measuredMinMs`, a measured span, used as a RATE and never shown.
//   * WHEN IT ENDED — the row's own `completed`/`failed` state, off the wire. Never a timer,
//     never an inference from the clock running out.
//
// THE THREE THINGS IT REFUSES TO DO
// =================================
//   1. IT NEVER COMPLETES ON TIME PASSING. At `measuredMinMs` it stops at PACE_ALMOST and
//      holds, still, for as long as the wait lasts — 24 more seconds at the longest boundary
//      ever measured (62029 ms). Only a frame off the wire fills it.
//   2. IT NEVER OUTLIVES WHAT IT IS PACING. The bar is drawn only while the band is
//      DESCRIBING that row: the instant another signal takes over the sentence, or the band
//      goes quiet (QUIET_AFTER_MS with nothing arriving — a child that dies mid-compaction),
//      the bar goes with the description. `compaction-notice.js` fixed the truth for the
//      sentence; the bar obeys that one rather than a second one of its own. A bar left
//      sitting at almost-full over a dead child would be exactly the spinner-that-keeps-
//      spinning this whole band exists to remove.
//   3. IT NEVER PUBLISHES A NUMBER. No percentage, no countdown, no `aria-valuenow` — the
//      element is `aria-hidden`, like the mark. A `role="progressbar"` owes a value, and any
//      value it could carry would be a proportion of a span that is not this wait's.
//
// THE CURVE is the splash bar's, because the CEO named the splash bar: mostly linear with one
// gentle surge early that fades out (`splash.js` BAR_SURGE = 0.12), and deliberately NOT an
// ease-out, since the classic "stuck at 95%" feeling IS an ease-out. What was NOT borrowed is
// the mechanism: the splash bar knows its own hold and lands at 100% exactly when the curtain
// lifts. This one does not know when it ends, which is the entire problem, and is why it
// holds instead of landing.
// ---------------------------------------------------------------------------------------

/// WHERE THE BAR STOPS AND WAITS. 0.92 of a 604px-wide bar at the band's capped reading width
/// (680px, less 28px of padding each side, less the 10px mark and its 10px gap) leaves
/// 604 x 0.08 = 48.3px of empty track — a gap the eye reads as "not finished" across the
/// room, where 0.95 leaves 30px and starts to read as a rounding error.
const PACE_ALMOST = 0.92;

/// The splash bar's early surge, verbatim (`splash.js` BAR_SURGE). `u + 0.12 sin(2 pi u)(1-u)`
/// is monotonic on [0,1] and is exactly 0 and 1 at the ends, so the bar never stalls, never
/// goes backwards, and arrives at PACE_ALMOST exactly at `measuredMinMs`.
const PACE_SURGE = 0.12;

/// ONE BAR-LENGTH OF CATCH-UP, in ms — the case the CEO did not name, and the one that decides
/// whether this is honest: a wait that ends FASTER than the shortest ever measured.
///
/// The bar is then somewhere short of almost-full and the ending is a fact. Snapping from a
/// third to full is the jump that makes a person distrust every bar they meet afterwards, so
/// the paint CATCHES UP at a fixed speed of one bar-length per 700ms — bounded below by
/// PACE_LAND_MIN_MS, and never longer than the wait it is drawing (see `paceLandingMs`).
///
/// The SPEED is fixed rather than the duration, so how far it had to come is legible in how
/// long the sweep takes. It is 59x the climbing rate (one bar-length per ~41s) and does not
/// pretend to be work: the work is already over, and this is the paint arriving after it.
const PACE_LAND_FULL_MS = 700;

/// The floor on that catch-up. 180ms is the settle transition's own duration, inside §17.4's
/// allowed 150–220ms band; below it a movement stops being read as a movement and becomes a
/// jump. It is what the ordinary case gets — from PACE_ALMOST there are only 8 points to
/// travel, which at full speed would be 56ms.
const PACE_LAND_MIN_MS = 180;

/// The splash strike's easing, so the landing belongs to the same family as the screen the
/// CEO pointed at (`splash.css` `splash-strike-fill`).
const PACE_LAND_EASE = "cubic-bezier(0.25, 0.6, 0.35, 1)";

/// THE BAND'S REPAINT INTERVAL, and the climbing bar's transition duration, which have to be
/// THE SAME NUMBER or the interpolation is wrong: each repaint asks the bar to travel to the
/// position it will hold when the next repaint arrives, so a transition shorter than the tick
/// stops early and one longer than it never gets there. It was written twice before it was
/// named once, which is the kind of pair that drifts.
const WAIT_TICK_MS = 1000;

/// The id of the span whose position was last PAINTED, so the first paint of a span can land
/// at its true position with no transition. Without it, a bar on a compaction this window
/// joined 20s late would sweep up from zero — animating through positions it was never at.
let pacePaintedId = null;

/// One record for the live turn of the thread ON SCREEN. Cleared at the turn's terminal
/// status, so nothing here outlives the turn it describes.
///
///   startedAt   the LEDGER's, via `rich://turn-status`. Null while `queued`.
///   acceptedAt  when this window first saw the turn. The only clock available while
///               `startedAt` is null, and the copy says whose clock it is.
///   lastAt      the instant of the last accepted signal — or of the moment this window
///               started watching, on a turn it joined late.
///   lastWhat    a description of that signal, or null. An activity row's is the BACKEND's,
///               verbatim.
///   signals     accepted signals observed for this turn. Zero is a real state, not a gap.
///   fromStart   false when the CEO opened a thread whose turn was already running, so the
///               band never says "nothing has come back yet" about work it simply did not
///               watch.
let waitTurn = null;
// Evidence belongs to the turn, including while its thread is off screen.
const waitHistory = new Map();
let waitBandEl = null;
let waitTimer = null;
let waitLastPaintAt = 0;
/// One announcement per quiet stretch. §18 forbids announcing a ticking timer; this is a
/// single state change, said once.
// The acknowledgement lives on each wait record, so reloading cannot announce it again.

/// Record a signal against the live turn. Called ONLY where the timeline ACCEPTED the event
/// (`!r.rejected`) — the fence has already decided whether the payload belongs to the
/// thread on screen and this never second-guesses it.
function noteTurnSignal(turnId, what) {
  if (!waitTurn || waitTurn.turnId !== turnId) return;
  const now = Date.now();
  // Whether the SENTENCE is about to change, decided before the value is overwritten.
  const described = !!what && what !== waitTurn.lastWhat;
  waitTurn.lastAt = now;
  waitTurn.signals += 1;
  if (what) {
    waitTurn.lastWhat = what;
    waitTurn.whatAt = now;
  }
  // THE BAR CANNOT OUTLIVE THE SENTENCE IT PACES. The moment a different signal takes over
  // the description, whatever the bar was drawing is no longer what the band is talking
  // about, so it goes. A signal that carries no description (a worker row, arriving text)
  // leaves the sentence alone and therefore leaves the bar alone. `notePacedActivity` runs
  // FIRST on an activity row and has already refreshed `summary` for the row's own ending,
  // so "Making room" -> "Made room" is a continuation and not a replacement.
  if (what && waitTurn.pace && what !== waitTurn.pace.summary) waitTurn.pace = null;
  if (waitTurn) waitTurn.quietAnnounced = false;
  flashWaitMark();
  // A streaming reply delivers a delta every few tens of milliseconds (measured p50 62ms,
  // above), so the ticker owns the once-a-second repaint and this forces only the frames
  // where the sentence actually changes: the first signal, a new description, or leaving
  // the quiet state. Without the `described` clause the band went on showing the previous
  // activity for up to a second after Rich had started writing.
  if (waitTurn.signals === 1 || described || now - waitLastPaintAt > 400) renderWaitBand();
}

/// Take the pace off an activity row, or drop the one being drawn.
///
/// Called for EVERY activity row and before `noteTurnSignal`, so the band repaints once with
/// both the new sentence and the bar that belongs to it.
///
/// A row without a `measuredMinMs` is not paceable and takes the bar down with it — it is
/// about to replace the sentence anyway. A row WITH one either opens a new span or continues
/// the one already being drawn, and the two are told apart by the row's id, which is stable
/// across a whole compaction (`machinery.rs` `merge_into` keeps the OPENING record's
/// `machinery_id`, which is what makes the announcement, its 30-second heartbeats and its
/// ending one row rather than four).
function notePacedActivity(p) {
  if (!waitTurn || waitTurn.turnId !== p.turnId) return;
  const minMs = typeof p.measuredMinMs === "number" && p.measuredMinMs > 0 ? p.measuredMinMs : null;
  const startedAt = typeof p.startedAt === "number" ? p.startedAt : null;
  const summary = typeof p.summary === "string" && p.summary.trim() ? p.summary.trim() : null;
  if (!minMs || !startedAt || !p.id || !summary) {
    waitTurn.pace = null;
    return;
  }
  // The wire's word for "the wait is over", and the ONLY thing that fills the bar. Both
  // endings count: `timeline.rs` gives the CEO one `completed` state for a compaction that
  // succeeded and one that was abandoned, because what ended is the PAUSE, and the two are
  // told apart in the sentence rather than in the state.
  const ended = p.state === "completed" || p.state === "failed";
  const pace = waitTurn.pace && waitTurn.pace.id === p.id ? waitTurn.pace : null;
  if (!pace) {
    const opened = { id: p.id, minMs, startedAt, summary, doneAt: null, landMs: PACE_LAND_MIN_MS };
    if (ended) {
      const from = pacePosition(opened, Date.now());
      opened.doneAt = Date.now();
      opened.landMs = paceLandingMs(opened, from);
    }
    waitTurn.pace = opened;
    return;
  }
  pace.summary = summary;
  if (ended && pace.doneAt === null) {
    // Read WHERE IT HAD GOT TO before the ending is recorded, because from here on the
    // position is 1 and the distance still to travel would be unrecoverable.
    const from = pacePosition(pace, Date.now());
    pace.doneAt = Date.now();
    pace.landMs = paceLandingMs(pace, from);
  }
}

/// WHERE THE BAR IS, 0 to 1, as a pure function of two instants and one measured span.
///
/// Before `measuredMinMs` has elapsed it is climbing. After it, it is exactly PACE_ALMOST and
/// stays there — there is no branch that lets time alone carry it past that point. Only
/// `doneAt`, which is a frame off the wire, returns 1.
function pacePosition(pace, nowMs) {
  if (!pace) return null;
  if (pace.doneAt !== null) return 1;
  const u = Math.max(0, Math.min(1, (nowMs - pace.startedAt) / pace.minMs));
  const eased = u + PACE_SURGE * Math.sin(2 * Math.PI * u) * (1 - u);
  return PACE_ALMOST * Math.max(0, Math.min(1, eased));
}

/// How long the catch-up to full may take, from wherever the bar had got to.
///
/// One bar-length per PACE_LAND_FULL_MS, floored at PACE_LAND_MIN_MS so it reads as a
/// movement, and CAPPED AT THE WAIT ITSELF: a catch-up may never take longer than the thing
/// it is drawing. That last clause is what disposes of the abandoned attempt — `cellT1` holds
/// two compactions that ended 1ms after they began (`too_few_groups`, what a 2% threshold
/// override does to a conversation with nothing to summarize), and a 644ms gold sweep over a
/// 1ms event would make a non-wait look like a wait. It gets the 180ms floor instead.
function paceLandingMs(pace, from) {
  const remaining = Math.max(0, 1 - (from || 0));
  const waited = Math.max(0, (pace.doneAt || Date.now()) - pace.startedAt);
  return Math.max(PACE_LAND_MIN_MS, Math.min(remaining * PACE_LAND_FULL_MS, waited));
}

/// The mark's ONE animation, played once per arriving signal and never on a loop. The class
/// is removed, a reflow forced and the class re-added, so consecutive signals each get
/// their own flash instead of being coalesced into one.
function flashWaitMark() {
  if (!waitBandEl) return;
  const mark = waitBandEl.querySelector(".wait-mark");
  if (!mark) return;
  mark.classList.remove("wait-mark--flash");
  void mark.offsetWidth;
  mark.classList.add("wait-mark--flash");
}

/// The band sits at the top of the composer zone rather than in the timeline, for one
/// reason the reproduction made obvious: the duration row scrolls with the conversation, so
/// a CEO who scrolls up to re-read his own question takes the app's only sign of life off
/// the screen with it. This is where his eyes already are — directly over the box he types
/// in — and it is there at every scroll position.
function ensureWaitBand() {
  if (waitBandEl && waitBandEl.isConnected) return waitBandEl;
  const zone = el("composer-zone");
  if (!zone) return null;
  const band = document.createElement("div");
  band.id = "turn-wait";
  band.className = "turn-wait";
  // `role="status"` with `aria-live="off"`, for the same reason `#conversation` carries the
  // pair: the elapsed line rewrites itself every second, and a polite live region wrapped
  // around a ticking clock is what §18's "do not announce every timer tick" forbids. The one
  // thing worth saying aloud — the turn going quiet — is announced once, below.
  band.setAttribute("role", "status");
  band.setAttribute("aria-live", "off");
  // `data-contrast-role="indicator"` puts the mark under the SHIPPING contrast gate
  // (`tests/contrast.js`, which holds every declared indicator to 3:1 in both themes)
  // rather than only under this feature's own suite. The mark is the one non-text thing in
  // the band that carries meaning, and `.tl-pulse` reaching 1.40:1 unnoticed is precisely
  // what happens to an indicator no gate is walking.
  band.innerHTML =
    '<span class="wait-mark" data-contrast-role="indicator" aria-hidden="true"></span>' +
    '<span class="wait-head"></span>' +
    '<span class="wait-time"></span>' +
    '<span class="wait-detail"></span>' +
    // `aria-hidden` and no `role="progressbar"`: see THE PACED BAR above. Both elements are
    // declared indicators so the SHIPPING contrast gate walks them — the track's border
    // carries the bar's extent and the fill carries how far along it is, and an indicator no
    // gate walks is how `.tl-pulse` reached 1.40:1 unnoticed.
    '<span class="wait-pace" data-contrast-role="indicator" aria-hidden="true" hidden>' +
    '<span class="wait-pace-fill" data-contrast-role="indicator"></span>' +
    "</span>";
  zone.insertBefore(band, zone.firstChild);
  waitBandEl = band;
  return band;
}

function removeWaitBand() {
  // Snapshot resets can bypass renderWaitBand. Keep the space until
  // release, then paint the current turn (which may already be new).
  if (waitBandEl && deferWhilePressed(el("composer-zone"), renderWaitBand)) return;
  if (waitBandEl && waitBandEl.isConnected) waitBandEl.remove();
  waitBandEl = null;
}

/// WHAT THE BAND SAYS, as a pure function of what has been observed — separate from the DOM
/// so a suite can assert on the sentence rather than on a picture of it.
///
/// Headlines follow the observed turn status. "Rich is thinking" is the CEO's own words for
/// the moment before anything comes back from Rich (2026-10-17 08:13Z, replacing "Rich has
/// your message · Waiting to start"): a queued turn, and a working one with no reply, step
/// or worker row yet, which is where the request classifier's second falls. It is general
/// waiting copy, not a model-phase claim: this wire still reports `phase: unknown`.
function waitBandCopy(t, nowMs) {
  const quietMs = nowMs - t.lastAt;
  const quiet = quietMs >= QUIET_AFTER_MS;

  let head;
  if (t.status === "queued" || (t.status === "working" && t.signals === 0)) head = "Rich is thinking";
  else if (t.status === "recovering") head = "Rich is picking this back up";
  else if (t.status === "stopping") head = "Rich is letting go of this turn";
  else head = "Rich is working";

  // ONE TIMER, AND IT IS THE CONVERSATION'S (product hunt 2026-10-15, finding 22). This band
  // used to repeat the duration row's number, and the two ticked on separate one-second
  // intervals, so nightly 57 showed "Working for 6s" in the conversation and "Rich is working
  // 5s" here for the same wait. The row's `Working for {duration}` is the timer the design
  // specifies (§6.1), so the band carries a number only while that row has none: `queued`,
  // where the ledger holds no `started_at` yet and the only honest clock is the one this
  // window watched.
  const time = t.status === "queued" ? window.RichTimeline.formatDuration(nowMs - t.acceptedAt) : "";
  const gap = window.RichTimeline.formatDuration(quietMs);

  let detail;
  if (quiet) detail = "Nothing new for " + gap;
  else if (t.status === "queued") detail = "";
  // NOTHING YET IS SAID BY SAYING NOTHING — the absence report is gone, and it was measured
  // out rather than argued out. Ray's `.20260920.1` walk in the VM
  // (`docs/verification/2026-09-20-nightly-1.2.0-nightly.20260920.1-mac-to-phone-in-the-vm-audit.md`,
  // defect 2) put "Nothing has come back yet" on the real window for **10.8 s (m1), 10.5 s
  // (m2), 12.7 s (m3), 14.5 s (m4), 13.0 s (m5)** on five turns that were all perfectly
  // healthy, and named what that costs: *"Two sentences are competing and one of them is
  // discouraging. 'Rich is working' with a live timer is the reassuring half. 'Nothing has
  // come back yet' is a report of absence, and it is the last line, which is where the eye
  // settles. After ten seconds of reading that a reasonable person concludes something is
  // stuck."* That is the 2026-09-06 report — *"it looks like a crashed application"* — being
  // reproduced by the very band written to answer it.
  //
  // **Why the line is dropped rather than reworded.** There is genuinely nothing true left to
  // put here. The headline already says the turn is alive and the timer already says how long,
  // so every candidate sentence is either a second copy of those two or an invented phase —
  // and `phase` is `unknown` on every message this runtime emits, which is the one thing this
  // suite's FABRICATION list exists to stop. An empty detail states the same fact as the old
  // sentence, in the only register that adds no discouragement: it says nothing, because
  // nothing is what has happened.
  //
  // **Nothing is lost at the end that matters.** The silence still gets named — by the `quiet`
  // branch above, at QUIET_AFTER_MS (35 s), which is where the wire's own two 30-second
  // heartbeats have already failed to arrive and the absence is finally evidence rather than
  // an ordinary young turn. Before that instant the absence is not news; after it, it is, and
  // it is still reported in the attention tone exactly as before.
  //
  // **`fromStart` only.** A turn this window JOINED LATE keeps "Nothing new for <gap>": there
  // the age of the silence is information he does not otherwise have, because the window did
  // not watch the turn's first seconds and its timer cannot stand in for them.
  //
  // `.wait-detail` reserves its line height in `style.css` so the band does not jump by a
  // whole 22.4px row the moment the first signal arrives.
  else if (t.signals === 0 && t.fromStart) detail = "";
  else if (t.signals === 0) detail = "Nothing new for " + (gap || "a moment");
  else if (t.lastWhat) {
    const age = window.RichTimeline.formatDuration(nowMs - t.whatAt);
    detail = t.lastWhat + (age ? " · " + age + " ago" : "");
  }
  else detail = "Last update " + (gap ? gap + " ago" : "just now");

  // THE BAR IS PART OF THE SENTENCE, not a second opinion beside it. It is drawn only while
  // the band is describing the row it paces and is in the working tone:
  //
  //   * `quiet` — nothing has arrived for QUIET_AFTER_MS. The band has just stopped saying
  //     what it last saw and started naming the silence, which is what a child dying
  //     mid-compaction produces, and the bar stops with the sentence rather than a moment
  //     later. Two missed 30-second heartbeats is not "still making room".
  //   * `stopping` — the CEO asked for this turn to end. Whatever the child is still doing
  //     inside it, pacing it toward a finish is not what he is waiting to see.
  //   * `queued` — nothing has started, so there is nothing to pace.
  const paceable = !quiet && t.status !== "queued" && t.status !== "stopping";
  const pace =
    t.pace && paceable
      ? { id: t.pace.id, done: t.pace.doneAt !== null, position: pacePosition(t.pace, nowMs), landMs: t.pace.landMs }
      : null;

  return {
    head,
    time: time || "",
    detail,
    pace,
    tone: quiet ? "quiet" : t.status === "queued" ? "queued" : "working",
  };
}

/// Paint the bar, or take it off the screen. The ONE writer of the fill's width and of its
/// transition, so what the bar is doing and how it is allowed to move are decided together.
function renderWaitPace(band, copy) {
  const track = band.querySelector(".wait-pace");
  const fill = band.querySelector(".wait-pace-fill");
  if (!track || !fill) return;
  if (!copy.pace) {
    track.hidden = true;
    fill.style.transition = "none";
    fill.style.width = "0%";
    pacePaintedId = null;
    return;
  }
  track.hidden = false;
  const first = pacePaintedId !== copy.pace.id;
  // §18: no motion for anyone who has asked for none. The bar still ADVANCES under reduced
  // motion — it steps once a second with the band's own tick, which is the same evidence
  // arriving at the same rate, just not interpolated. A loading bar that does not move is a
  // broken loading bar (`splash.js` makes the same call for the same reason).
  const still = first || window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  // Two durations and two easings, ONE expression. While it climbs the tick owns the clock,
  // so the transition is exactly WAIT_TICK_MS of linear interpolation between two true
  // positions — the span the next repaint will replace. When it lands, the catch-up is a
  // measured distance at a fixed speed (`paceLandingMs`) on the splash strike's own easing.
  const ms = copy.pace.done ? Math.round(copy.pace.landMs) : WAIT_TICK_MS;
  fill.style.transition = still ? "none" : "width " + ms + "ms " + (copy.pace.done ? PACE_LAND_EASE : "linear");
  fill.style.width = (copy.pace.position * 100).toFixed(3) + "%";
  pacePaintedId = copy.pace.id;
}

function balancePaused() {
  return !!threadRow(activeThreadId)?.chat?.balance_pause;
}

function renderWaitBand() {
  if (deferWhilePressed(el("composer-zone"), renderWaitBand)) return;
  const pending = visiblePendingSend();
  const opening = mainView === "opening" && openingThread;
  if (!opening && (mainView !== "conversation" || balancePaused() || (!waitTurn && !pending))) {
    removeWaitBand();
    return;
  }
  const band = ensureWaitBand();
  if (!band) return;
  waitLastPaintAt = Date.now();
  const pendingMs = pending ? waitLastPaintAt - pending.startedAt : 0;
  const returning = opening && opening.previousModel.threadId === opening.threadId;
  const copy = opening ? {
    head: "Opening conversation",
    time: window.RichTimeline.formatDuration(waitLastPaintAt - opening.startedAt) || "",
    detail: opening.stopError || ([...opening.previousModel.turns.values()].some(t => t.live && t.status === "stopping")
      ? (returning ? "Stopping work in this conversation" : "Stopping work in the previous conversation")
      : [...opening.previousModel.turns.values()].some(t => t.live)
      ? (returning ? "This conversation is still working. Press Stop to stop that work."
        : "The previous conversation is still working. Press Stop to stop that work.")
      : opening.cached ? "" : "Waiting for its saved messages"),
    tone: waitLastPaintAt - opening.startedAt >= QUIET_AFTER_MS ? "quiet" : "queued",
    pace: null,
  } : waitTurn ? waitBandCopy(waitTurn, waitLastPaintAt) : {
    head: "Sending your message",
    time: window.RichTimeline.formatDuration(pendingMs) || "",
    detail: "Waiting for Rich to accept it",
    tone: pendingMs >= QUIET_AFTER_MS ? "quiet" : "queued",
    pace: null,
  };
  band.dataset.tone = copy.tone;
  band.querySelector(".wait-head").textContent = copy.head;
  band.querySelector(".wait-time").textContent = copy.time;
  band.querySelector(".wait-detail").textContent = copy.detail;
  renderWaitPace(band, copy);
  offerCallList(band, waitLastPaintAt);
  if (copy.tone === "quiet" && !(opening || waitTurn || pending).quietAnnounced) {
    (opening || waitTurn || pending).quietAnnounced = true;
    announce(copy.head + ". " + copy.detail + ".");
  }
}

/// Once a second while a turn is live, and dead stopped while the window is hidden — the
/// same rule and the same reason as the timeline's own timer (§6.2: recompute from
/// timestamps on return, never accumulate).
function startOrStopWaitTimer() {
  const active = openingThread || waitTurn || visiblePendingSend();
  if (active && !waitTimer && !document.hidden) {
    waitTimer = window.setInterval(renderWaitBand, WAIT_TICK_MS);
  } else if ((!active || document.hidden) && waitTimer) {
    window.clearInterval(waitTimer);
    waitTimer = null;
  }
}

/// Drive the band from a `rich://turn-status` the timeline accepted.
///
/// A TERMINAL STATUS ENDS IT, and that is the half of this feature the report is really
/// about: the turn's own outcome — the completed duration row, or §21's failure card — is
/// what the CEO reads next, and a band still saying "Rich is working" over a failure card
/// would be the reassurance-after-death this whole change exists to remove.
function syncWaitBand(payload, opts) {
  const live = payload.status === "queued" || payload.status === "working" || payload.status === "recovering";
  // HIS ANSWER IS COMPLETE (product hunt 2026-10-15, finding 21): "Rich is working" stood over
  // a finished answer for about 22 s while the turn wrote out a withheld duplicate. The turn
  // is still live for everything else (Stop, and a message he sends steers it as before);
  // only the band goes, exactly as a terminal status takes it.
  if (!live || payload.answered === true) {
    waitHistory.delete(payload.turnId);
    if (waitTurn && waitTurn.turnId !== payload.turnId) return;
    waitTurn = null;
    startOrStopWaitTimer();
    renderWaitBand();
    return;
  }
  const now = Date.now();
  const restored = opts && opts.joinedLate && waitHistory.get(payload.turnId);
  if (restored) {
    waitTurn = restored;
    waitTurn.status = payload.status;
    if (typeof payload.startedAt === "number") waitTurn.startedAt = payload.startedAt;
  } else if (!waitTurn || waitTurn.turnId !== payload.turnId) {
    waitTurn = {
      turnId: payload.turnId,
      status: payload.status,
      startedAt: typeof payload.startedAt === "number" ? payload.startedAt : null,
      acceptedAt: now,
      lastAt: now,
      lastWhat: null,
      whatAt: now,
      activityAnnouncements: new Set(),
      signals: 0,
      // Nothing is being paced yet, and nothing is carried over from the previous turn — a
      // bar belongs to the row that declared it, and that row belongs to one turn.
      pace: null,
      fromStart: !(opts && opts.joinedLate),
    };
    if (waitTurn) waitTurn.quietAnnounced = false;
  } else {
    // A status TRANSITION is evidence of life and moves the silence clock, but it is not
    // something coming back from Rich — `signals` counts content only, so `queued` ->
    // `working` can never turn "Nothing has come back yet" into a claim that something did.
    waitTurn.status = payload.status;
    if (typeof payload.startedAt === "number") waitTurn.startedAt = payload.startedAt;
    waitTurn.lastAt = now;
    if (waitTurn) waitTurn.quietAnnounced = false;
  }
  waitHistory.set(payload.turnId, waitTurn);
  startOrStopWaitTimer();
  renderWaitBand();
  if (!(opts && opts.joinedLate)) flashWaitMark();
}

/// The CEO's own stop, from `stop_turn`'s durable answer rather than from an event — the
/// same one status `timeline.js` sets from a command return, and for the same reason: the
/// request is fsync'd before the call returns, so "you asked me to stop" is already a fact.
function markWaitStopping(turnId) {
  if (!waitTurn || (turnId && waitTurn.turnId !== turnId)) return;
  waitTurn.status = "stopping";
  waitTurn.lastAt = Date.now();
  if (waitTurn) waitTurn.quietAnnounced = false;
  renderWaitBand();
}

/// A thread switch, or a snapshot reload. The band belongs to the thread on screen, so it is
/// dropped and re-established from the reloaded model — never carried across, which would
/// attribute one thread's work to another. A turn found this way is marked `joinedLate`: the
/// window did not watch its first seconds and must not report on them.
function resetWaitBandForThread() {
  waitTurn = null;
  removeWaitBand();
  for (const [turnId, t] of timelineModel.turns) {
    if (!t.live || t.answered) continue;
    const hadEvidence = waitHistory.has(turnId);
    syncWaitBand({ turnId, status: t.status, startedAt: t.startedAt }, { joinedLate: true });
    // A snapshot carries the actual latest activity instant. Restoring it must not make
    // a 25-second-old heartbeat look as though it arrived when the window opened.
    const items = [...timelineModel.items.values()].filter((item) =>
      item.turnId === turnId && item.slot === "stream" && item.visibility === "ceo");
    const instant = (item) => item.updatedAt ?? item.at ?? item.completedAt ?? item.createdAt;
    items.sort((a, b) => instant(a) - instant(b));
    const last = items[items.length - 1];
    if (last && typeof instant(last) === "number" && (!hadEvidence || instant(last) > waitTurn.lastAt)) {
      waitTurn.lastAt = instant(last);
      waitTurn.signals = Math.max(1, waitTurn.signals);
      const described = [...items].reverse().find((item) => item.summary || item.kind === "rich_message");
      waitTurn.lastWhat = described ? described.summary || "Writing the reply" : null;
      waitTurn.whatAt = described ? instant(described) : waitTurn.lastAt;
      if (described && described.kind === "activity") notePacedActivity(described);
      else waitTurn.pace = null;
    }
    renderWaitBand();
    return;
  }
  renderWaitBand();
  startOrStopWaitTimer();
}

/// The band is a live-turn surface and belongs only to the conversation. Leaving that view
/// (the entity screen, the unbound screen) takes it with it.
function hideWaitBandOffConversation() {
  if (mainView !== "conversation" && mainView !== "opening") removeWaitBand();
  else renderWaitBand();
}

/// READ-ONLY, for the acceptance harness: the sentence the band is showing and the evidence
/// it was derived from. It exposes nothing the DOM does not already carry.
window.__RICHOS_WAIT__ = () =>
  waitTurn
    ? Object.assign({}, waitTurn, {
        copy: waitBandCopy(waitTurn, Date.now()),
        quietAfterMs: QUIET_AFTER_MS,
        // The bar's own constants, so a suite asserts the PROPERTY ("it stops short of full
        // and holds") against the value the product actually runs, instead of retyping it.
        paceAlmost: PACE_ALMOST,
        paceLandFullMs: PACE_LAND_FULL_MS,
        paceLandMinMs: PACE_LAND_MIN_MS,
      })
    : null;

/// A READ-ONLY handle on the timeline model, for the acceptance harness and for anyone
/// debugging a render against a live shell. It exposes nothing the DOM does not already
/// carry — the model IS the CEO view, gated in Rust before it ever reached this file — so
/// it cannot be a leak path. It is a getter, not the object, so nothing can be swapped
/// underneath the renderer through it.
window.__RICHOS_TIMELINE__ = () => timelineModel;

/// RE-READ WHAT DID NOT LOAD. The notice is rendered once, at boot, because that is when a
/// ledger is replayed — there is no second load for it to react to. So a harness driving
/// the not-clean states needs a way to ask for the render again after it has set them, and
/// this is it. It takes no arguments and invents no state: it calls the same command the
/// boot path calls and renders whatever comes back, so a suite can never paint a notice the
/// backend did not produce.
window.__RICHOS_HISTORY_NOTICE__ = () => renderHistoryNotice();

composerEl.addEventListener("submit", (e) => {
  e.preventDefault();
  send();
});
// The launch question can appear between keystrokes. Leave native typing,
// paste and composition in the textarea. Only explicit navigation selects a
// company and any edit clears that selection before Return can confirm it.
let startupChoices = null;

function clearStartupChoice() {
  const row = startupChoices?.selected;
  if (!row) return;
  row.setAttribute("aria-selected", "false");
  delete row.dataset.highlighted;
  inputEl.removeAttribute("aria-activedescendant");
  startupChoices.selected = null;
}

function endStartupChoices() {
  if (!startupChoices) return;
  clearStartupChoice();
  startupChoices = null;
  inputEl.removeAttribute("aria-controls");
}

function navigateStartupChoices(e) {
  const { selected } = startupChoices;
  if (e.key === "Enter" && !e.shiftKey) {
    if (e.repeat) return true;
    if (!selected) return false; // normal Send, held until a company is chosen
    selected.click();
    return true;
  }
  if (e.altKey || e.metaKey || e.ctrlKey) return false;
  if (!["ArrowUp", "ArrowDown", "Tab"].includes(e.key)) return false;
  const backward = e.key === "ArrowUp" || (e.key === "Tab" && e.shiftKey);
  const rows = Array.from(entityPickerListEl.children); // follow any live reordering
  const at = selected ? rows.indexOf(selected) : backward ? 0 : -1;
  const row = rows[(at + (backward ? -1 : 1) + rows.length) % rows.length];
  clearStartupChoice();
  startupChoices.selected = row;
  row.dataset.highlighted = "";
  row.setAttribute("aria-selected", "true");
  inputEl.setAttribute("aria-activedescendant", row.id);
  row.scrollIntoView({ block: "nearest" });
  return true;
}

for (const type of ["compositionstart", "paste", "beforeinput", "input"]) {
  inputEl.addEventListener(type, clearStartupChoice);
}
inputEl.addEventListener("keydown", (e) => {
  if (e.isComposing || e.keyCode === 229) return;
  if (startupChoices && navigateStartupChoices(e)) {
    e.preventDefault();
    return;
  }
  if (e.key === "Enter" && !e.shiftKey) {
    e.preventDefault();
    send();
  }
});

// THE FIELD GROWS (round 51): "by default two lines", then one line at a time, "expand up to
// ten and a half lines", then it scrolls with the top line fading out. The limits are read off
// the field's own line height, so the Text size row moves them with the text.
function autoGrow() {
  const line = parseFloat(getComputedStyle(inputEl).lineHeight) || 24;
  const min = line * 2;
  const max = line * 10.5;
  // Measured at zero height without the ease, so `scrollHeight` is the text's own height; then
  // the ease is put back for the step to the new height.
  const before = inputEl.style.height;
  inputEl.style.transition = "none";
  inputEl.style.height = "0px";
  const want = Math.min(max, Math.max(min, inputEl.scrollHeight));
  inputEl.style.height = before || min + "px";
  void inputEl.offsetHeight;
  inputEl.style.transition = "";
  inputEl.style.height = want + "px";
  inputEl.style.overflowY = inputEl.scrollHeight > max + 1 ? "auto" : "hidden";
  window.requestAnimationFrame(fadeComposerEdges);
  // Every place the composer's words are swapped for another thread's calls this, so it is
  // also where the attachment tray and Talk to Rich's place follow them.
  if (window.RichAttachments) window.RichAttachments.sync();
  syncComposerShell(false);
}

/// "At line 11 it stops expanding and starts blurring out line one": text above what is shown
/// fades the top line, text below what is shown fades the bottom one.
function fadeComposerEdges() {
  const over = inputEl.scrollHeight - inputEl.clientHeight > 1;
  inputEl.classList.toggle("fade-top", over && inputEl.scrollTop > 1);
  inputEl.classList.toggle("fade-bottom", over && inputEl.scrollTop + inputEl.clientHeight < inputEl.scrollHeight - 1);
}
inputEl.addEventListener("scroll", fadeComposerEdges, { passive: true });
// The frame after `autoGrow` falls inside the 120ms height ease, so the fade read there sees the
// field still short of its words; once the ease ends nothing scrolls, and a draft that fits kept
// its last line faded (handover review rv-20261101T233343Z-3df357ad-08e9). Read it again when the
// height lands. With reduced motion there is no ease and the frame read is already final.
inputEl.addEventListener("transitionend", (e) => {
  if (e.target === inputEl && e.propertyName === "height") fadeComposerEdges();
});

// THE WIDTH MOVES TOO. A window, sidebar or Output-panel resize rewraps the words without a
// keystroke, and `autoGrow` keeps scrolling off while the words fit, so a draft that fitted could
// wrap past its height with nothing to scroll (mid-job review rv-20261101T215812Z-f1f1fca9-a259).
// The box is measured again whenever its WIDTH changes; its own height changes are ignored, so the
// height `autoGrow` writes does not call it again. The measuring waits for the next frame: a height
// written inside the observer's own callback is a layout change in the same pass, which WebKit
// reports as "ResizeObserver loop completed with undelivered notifications" (output.js, the
// Output panel's drag).
if (typeof ResizeObserver === "function") {
  let lastShellWidth = 0;
  let regrowQueued = false;
  new ResizeObserver((entries) => {
    const width = Math.round(entries[entries.length - 1].contentRect.width);
    if (!width || width === lastShellWidth) return;
    lastShellWidth = width;
    if (regrowQueued) return;
    regrowQueued = true;
    window.requestAnimationFrame(() => {
      regrowQueued = false;
      autoGrow();
    });
  }).observe(inputShellEl);
}

// ---- TALK TO RICH'S PLACE (round 51) ---------------------------------------------------------
//
// His follow-up recording: before anything is typed, "click to talk to Rich … and this icon of
// the same size that it is by default … you just put it here", at the start of the
// placeholder's second line; "once the user starts typing … types the first character then …
// the placeholder is going to disappear and then this talk to Rich button is going to move from
// the second line to this current position" in the row after the plus. Emptying the box brings
// it back up. ONE `#talk-toggle`, moved between slots and never doubled, so its handler, its
// name and its pressed state are the same button's wherever it is.
//
// AND IT NEVER MOVES WHEN TALK IS TOGGLED (his correction, 2026-11-01: "there shouldn't be any
// button jumping when the user toggles the talk to Rich button"). From the empty box it goes to
// the listening panel's line-two slot, which has the placeholder's exact geometry, with no
// glide; with words in the box it stays in the row while he talks. Only typing glides it.
/// The placeholder is drawn only while it can be true: the box empty and taking words, and the
/// button it points at there and pressable. A box switched off says why in its own placeholder,
/// and a Mac with no voice has no button to point at; both keep the field's own placeholder.
function composerBlank() {
  return inputEl.value.length === 0 && !inputEl.disabled && !talkToggleBtn.hidden && !talkToggleBtn.disabled;
}

function placeTalk(glide) {
  let want;
  if (voiceMode) want = talkPlace === "row" ? "row" : "voice";
  else want = composerBlank() ? "hint" : "row";
  inputShellEl.classList.toggle("is-blank", !voiceMode && want === "hint");
  if (want === talkPlace && talkToggleBtn.parentNode === talkSlots[want]) return;
  const from = talkPlace;
  const before = talkToggleBtn.getBoundingClientRect();
  const focused = document.activeElement === talkToggleBtn;
  talkSlots[want].appendChild(talkToggleBtn);
  if (focused) talkToggleBtn.focus({ preventScroll: true });
  for (const [name, slot] of Object.entries(talkSlots)) slot.classList.toggle("is-empty", name !== want);
  talkPlace = want;
  // The glide is typing's alone: between the placeholder's line two and the row.
  const typed = (from === "hint" && want === "row") || (from === "row" && want === "hint");
  if (!glide || !typed || !talkToggleBtn.animate || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const after = talkToggleBtn.getBoundingClientRect();
  const dx = before.left - after.left;
  const dy = before.top - after.top;
  if (!before.width || (!dx && !dy)) return;
  talkToggleBtn.animate(
    [{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "translate(0, 0)" }],
    { duration: 240, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" }
  );
  if (want === "hint") {
    const hint = el("composer-hint");
    if (hint && hint.animate) hint.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 180, easing: "ease-out" });
  }
}

/// What the box shows besides the words: whether Send has something to send (it fills with the
/// accent), Send gone while he talks (nothing typed to send), and Talk to Rich's place.
function syncComposerShell(glide) {
  const hasContent =
    inputEl.value.trim().length > 0 || !!(window.RichAttachments && window.RichAttachments.hasItems());
  inputShellEl.classList.toggle("has-content", hasContent);
  inputShellEl.classList.toggle("is-voice", voiceMode);
  if (voiceMode) sendBtn.hidden = true;
  placeTalk(glide);
}

inputEl.addEventListener("input", () => {
  clearVoiceDraftLine();
  syncDraftSpare();
  editDraftAuthorship();
  placeTalk(true);
  autoGrow();
  // §9.2's "replaces or sits beside send when the composer is empty" is a function of what
  // is in the box, so it is re-evaluated as he types.
  syncComposerMode();
  // The half-written sentence outlives the process. Debounced — see PARK_DEBOUNCE_MS.
  parkViewStateSoon();
});

// SCREENSHOTS AND FILES ON THE COMPOSER (CEO §86). The tray is keyed like the drafts: to the
// thread the composer is writing to, or to a company's new-thread draft, and to nothing while
// the home screen covers the composer. A file dropped while he looks at thread A is thread A's.
if (window.RichAttachments) {
  window.RichAttachments.init({
    bridge: Bridge,
    composerKey: () => {
      if (window.RichHome && window.RichHome.isOpen && window.RichHome.isOpen()) return null;
      if (mainView === "opening" && openingThread) return openingThread.threadId;
      if (mainView === "entity" && viewEntityId) return ENTITY_DRAFT_PREFIX + viewEntityId;
      if (mainView === "conversation") return activeThreadId || LAUNCH_TRAY;
      return null;
    },
    onChange: () => { syncDraftSpare(); syncComposerMode(); },
  });
  Bridge.listen("rich://glance-draft", async ({ payload }) => {
    if (!payload || typeof payload.requestId !== "string") return;
    const requestId = payload.requestId;
    const cancel = () => Bridge.invoke("glance_cancel_attachment", { requestId }).catch(() => {});
    const add = async (key) => {
      if (!await window.RichAttachments.addGlance(requestId, key)) await cancel();
      else inputEl.focus({ preventScroll: true });
    };
    try {
      if (homeIsUp()) window.RichHome.hide("glance-attachment");
      if (payload.thread) {
        await openThread(payload.thread);
        await add(payload.thread);
      } else {
        openEntityPicker((entityId) => {
          startNewChatIn(entityId);
          void add(ENTITY_DRAFT_PREFIX + entityId);
        }, { onCancel: cancel });
      }
    } catch {
      await cancel();
    }
  });
  // THE PLUS (round 50/51): macOS's own file picker, directly; the caret is back in the box
  // when it closes, whatever he chose.
  attachAddBtn.addEventListener("click", async () => {
    await window.RichAttachments.pick();
    inputEl.focus({ preventScroll: true });
  });
}

// BUST A BUG (round 21, `bug-report.js`): what the Settings button's "Bust a bug!" opens. It
// talks to the bridge itself and always shows the report in its own panel; what it needs from
// here is where the user was and the conversation's voice mode, to turn it off.
if (window.RichBug) {
  window.RichBug.init({
    bridge: Bridge,
    activeThread: () => (mainView === "conversation" || mainView === "unbound" ? activeThreadId : null),
    threadTitle: (threadId) => {
      const row = threadRow(threadId);
      return row ? row.display_title : "";
    },
    view: () => mainView,
    launchSend: () => launchSendStatus,
    voiceOn: () => voiceMode || !!voiceOpening,
    // Voice mode's own off path, the one the Talk to Rich button takes.
    voiceOff: () => exitVoiceMode(),
    noAudioLine,
    announce,
    toast: (text) => window.RichSettings && window.RichSettings.toast(text),
  });
}

// THE OUTPUT PANEL (output side-panel PRD §6, `output-panel.js`). It reads the record through
// the bridge itself; what it needs from here is the conversation it sits beside.
if (window.RichOutput) {
  window.RichOutput.init({
    bridge: Bridge,
    announce,
    isWide: () => isWide(),
    // His words and the time for a turn's group (§6.3), read from the conversation the shell
    // has loaded — `{turnId}:user` is the projection's id for what he said, and the turn record
    // holds the measured time worked. Null for a turn this conversation does not hold.
    turnInfo: (turnId) => {
      const model = timelineModel;
      if (!model || !turnId) return null;
      const said = model.items.get(turnId + ":user");
      const record = model.turns.get(turnId);
      if (!said && !record) return null;
      return {
        asked: said && said.text ? said.text : null,
        at: said && typeof said.createdAt === "number" ? said.createdAt : record && record.startedAt,
        workedMs: record && typeof record.activeMs === "number" ? record.activeMs : null,
      };
    },
    threadTitle: (threadId) => {
      const row = threadRow(threadId);
      return row ? row.display_title : "";
    },
    // One right-hand pane at a time (§6.1).
    onOpen: () => {
      window.RichProfile.close({ instant: true, keepFocus: true });
      closeSlideOver();
      closeWorkerInspector();
    },
    onLinksChanged: () => scheduleRender(),
    focusConversation: () => conversationEl.focus({ preventScroll: true }),
    moveComposer,
  });
}

// THE COMPOSER'S TWO HOMES (output side-panel PRD §9.4, slice S9). Open completely, the Output
// panel takes the whole stage and the composer floats at its bottom right — and it is THE SAME
// composer: this node, moved into `#op-float` and moved back, never a second form bound to the
// same state. So there is one draft, one attach tray, one voice state, one send path, and the
// blocked and scope lines come along unchanged; nothing below has to know which home it is in.
// `into` is the floating home, or null for its own place in the conversation. Focus stays where
// it was (a move takes it away), and the field is re-measured for its new width.
const composerZoneEl = el("composer-zone");
const composerHome = { parent: composerZoneEl.parentNode, next: composerZoneEl.nextSibling };

// JUMP TO LATEST SITS JUST ABOVE THE COMPOSER, WHATEVER ITS HEIGHT (§15; round 51's box grows from
// two lines to ten and a half and carries the tray). The zone's height is kept on the stage as
// `--composer-zone-h`, which `#jump-latest`'s `bottom` adds to; while the zone floats in the Output
// panel (§9.4) it takes no room in the stage, so the value is 0 there.
if (typeof ResizeObserver === "function") {
  const keepComposerHeight = () => {
    const home = composerZoneEl.parentNode === composerHome.parent;
    const h = home ? Math.round(composerZoneEl.getBoundingClientRect().height) : 0;
    composerHome.parent.style.setProperty("--composer-zone-h", h + "px");
  };
  new ResizeObserver(() => window.requestAnimationFrame(keepComposerHeight)).observe(composerZoneEl);
  keepComposerHeight();
}
// ---- THE INPUT AREA'S TOOLTIPS (round 51) ---------------------------------------------------
//
// His words, 2026-11-01: "keep the plus button … if I hover over this I'm getting this helpful
// tooltip". Round 51 draws its own (`build/parts/r51.js` "tooltips"), not the system's: every
// control in the box with a `data-tip` (the plus, Talk to Rich, the status line, Output, Stop,
// Send) shows `#composer-tip` above itself after the pointer rests 380ms, at once on keyboard
// focus, with its shortcut (`data-kbd`) beside the words, and puts it away when the pointer
// leaves, the focus goes or the control is pressed. The words are read when it is shown, so Talk
// to Rich's "Stop talking" is current.
const composerTipEl = el("composer-tip");
// `var`, not `let`: `renderDrillChip` reads it and can run before this line is reached.
var composerTipFor = null;
let composerTipTimer = null;

/// Count updates keep the button. If it was removed, transfer its tooltip
/// to the next chip or dismiss it when the status line is empty.
function keepComposerTip(chip) {
  if (!composerTipFor || composerTipFor.isConnected || !composerTipFor.classList.contains("drill-chip")) return;
  if (!chip) return hideComposerTip();
  composerTipFor = chip;
  chip.setAttribute("aria-describedby", "composer-tip");
}

function showComposerTip(target) {
  window.clearTimeout(composerTipTimer);
  // The status line was rebuilt while the pointer rested on it (its counts changed): the chip
  // under the pointer now is the one the tooltip is for.
  if (!target.isConnected && target.classList.contains("drill-chip")) target = drillChipEl.querySelector(".drill-chip") || target;
  if (!target.isConnected || !target.dataset.tip) return;
  composerTipFor = target;
  composerTipEl.textContent = target.dataset.tip;
  if (target.dataset.kbd) {
    const k = document.createElement("kbd");
    k.textContent = target.dataset.kbd;
    composerTipEl.appendChild(k);
  }
  composerTipEl.hidden = false;
  const r = target.getBoundingClientRect();
  const w = composerTipEl.offsetWidth;
  const h = composerTipEl.offsetHeight;
  composerTipEl.style.left = Math.round(Math.max(8, Math.min(window.innerWidth - w - 8, r.left + r.width / 2 - w / 2))) + "px";
  composerTipEl.style.top = Math.round(r.top - h - 8) + "px";
  target.setAttribute("aria-describedby", "composer-tip");
  void composerTipEl.offsetWidth;
  composerTipEl.classList.add("is-on");
}

function hideComposerTip() {
  window.clearTimeout(composerTipTimer);
  if (composerTipFor) composerTipFor.removeAttribute("aria-describedby");
  composerTipFor = null;
  // It fades out as it faded in (the round's 0.12s), then leaves the accessibility tree; with
  // reduced motion there is no fade and it leaves at once.
  const wasOn = composerTipEl.classList.contains("is-on");
  composerTipEl.classList.remove("is-on");
  if (!wasOn || !(parseFloat(getComputedStyle(composerTipEl).transitionDuration) > 0)) composerTipEl.hidden = true;
}
composerTipEl.addEventListener("transitionend", (e) => {
  if (e.propertyName === "opacity" && !composerTipEl.classList.contains("is-on")) composerTipEl.hidden = true;
});

function composerTipTarget(e) {
  const t = e.target instanceof Element ? e.target.closest("[data-tip]") : null;
  return t && composerZoneEl.contains(t) ? t : null;
}

composerZoneEl.addEventListener("mouseover", (e) => {
  const t = composerTipTarget(e);
  if (!t || t === composerTipFor) return;
  window.clearTimeout(composerTipTimer);
  composerTipTimer = window.setTimeout(() => showComposerTip(t), 380);
});
composerZoneEl.addEventListener("mouseout", (e) => {
  const t = composerTipTarget(e);
  if (t && !t.contains(e.relatedTarget)) hideComposerTip();
});
composerZoneEl.addEventListener("focusin", (e) => {
  const t = composerTipTarget(e);
  if (t && t.matches(":focus-visible")) showComposerTip(t);
});
// Replacing a hovered chip can lose its entire exit-event path. The next
// movement has a live target even then. Do not cut short a fade already begun
// by the normal mouseout handler.
document.addEventListener("mousemove", (e) => {
  if (e.target instanceof Node && composerZoneEl.contains(e.target)) return;
  window.clearTimeout(composerTipTimer);
  if (composerTipFor) hideComposerTip();
});
composerZoneEl.addEventListener("focusout", hideComposerTip);
composerZoneEl.addEventListener("pointerdown", hideComposerTip);
// A press from the keyboard too: what it did may have changed the words (Talk to Rich).
composerZoneEl.addEventListener("click", hideComposerTip);
window.addEventListener("blur", hideComposerTip);

function moveComposer(into) {
  const target = into || composerHome.parent;
  if (composerZoneEl.parentNode === target) return;
  const focused = composerZoneEl.contains(document.activeElement) ? document.activeElement : null;
  if (into) into.appendChild(composerZoneEl);
  else composerHome.parent.insertBefore(composerZoneEl, composerHome.next);
  if (focused) focused.focus({ preventScroll: true });
  autoGrow();
  // On the way home the conversation may still be widening from zero (the panel's .38s return
  // to the stop), and a field measured that narrow sizes itself several lines tall. Measure again
  // once the slide has landed.
  if (!into) window.setTimeout(autoGrow, 450);
}

// **THE TEXT SIZE MOVES THE FIELD TOO** — Ray's candidate .13 defect R1, and the CEO's own
// sentence about the composer is what it breaks: *"the 2 buttons at the bottom need to be
// either vertically center aligned relative to the text input or have the same height as the
// text input because otherwise it looks weird"*.
//
// `style.css` keeps that promise by derivation — `--control-h: calc(var(--field-h) + 2px)`,
// every size in rem off a root the scale multiplies — so the BUTTONS follow the Text size row
// on their own. The field does not, because `autoGrow()` writes its height INLINE in pixels
// and that declaration outlives the change. Every call site above is a keystroke, a send, a
// restored draft or a thread opening; none of them is a scale change.
//
// Ray measured the result in both directions, at 5x, in both themes and both window sizes:
// 100% -> 110%, the buttons go to 48 px and the field stays 46; 110% -> 100%, the field stays
// 48 and the buttons drop to 46. One character typed and they agree again. Two pixels,
// transient, self-healing — and visible at the one moment he is looking hardest at the
// composer, which is why it is worth one line.
//
// It listens for a SCALE change and not for the notification: `RichTheme.onChange` also fires
// for a theme change and for the opening screen's always-dark clamp, neither of which moves a
// metric, and re-running a layout write on them would be doing work to no purpose.
if (window.RichTheme && window.RichTheme.onChange) {
  let lastScale = window.RichTheme.scale();
  window.RichTheme.onChange((t) => {
    if (t.scale === lastScale) return;
    lastScale = t.scale;
    autoGrow();
  });
}

stopBtn.addEventListener("click", (e) => {
  e.preventDefault();
  stopTurn();
});

// §21's way out of the unbound screen: the §3.3 company question, which never guesses an entity.
// (The rail's button is "+ New chat or company" since round 32, wired beside its menu.)
el("unbound-new-thread").addEventListener("click", startNewThreadFlow);
el("nav-search").addEventListener("click", openSearch);
jumpLatestBtn.addEventListener("click", jumpToLatest);

// ---------------------------------------------------------------------------------------
// THE ADDITIVE §13 FAMILY — the seven events that drive the timeline
// (app/STREAMING.md "The additive live-work family")
//
// Every handler returns `{ structural, rejected, textOnly }`; this layer only decides
// whether to rebuild, to write one text node, or to do nothing. The fence, the visibility
// gate, the idempotent upsert and the supersession merge all live in `timeline.js`.
// ---------------------------------------------------------------------------------------
Bridge.listen("rich://turn-status", ({ payload }) => {
  callQuestionStatus(payload);
  // The send in line has been accepted: the next one may go (`sendLine`).
  if (payload.status === "queued" && !payload.supersedesTurnId && sendWaitingForAcceptance &&
      sendWaitingForAcceptance.threadId === payload.threadId) sendWaitingForAcceptance.leave();
  updateCachedThread("onTurnStatus", payload);
  if (eventsDuringHydration) {
    eventsDuringHydration.add(payload.turnId);
    if (payload.supersedesTurnId) eventsDuringHydration.add(payload.supersedesTurnId);
  }
  // Session-wide first, so a BACKGROUND thread's live turn is remembered and revived when
  // the CEO opens it (§2: "return to a running thread without losing its live state").
  if (payload.status === "queued" || payload.status === "working" || payload.status === "recovering") {
    const prev = sessionLiveTurns.get(payload.turnId);
    sessionLiveTurns.set(payload.turnId, {
      threadId: payload.threadId,
      startedAt: typeof payload.startedAt === "number" ? payload.startedAt : prev && prev.startedAt,
    });
  } else {
    sessionLiveTurns.delete(payload.turnId);
  }
  // The MERGE INSTRUCTION also has to reach the session registry, or a crashed turn would
  // stay "live" forever in a thread nobody is looking at.
  if (payload.supersedesTurnId) sessionLiveTurns.delete(payload.supersedesTurnId);

  // A user may leave the thread before its acceptance/rejection comes back. Keep the
  // invocation's own model current as well, so a background accepted turn never becomes
  // an "unsent" draft merely because its event was fenced out of the visible thread.
  for (const request of pendingSends.values()) {
    if (request.model === timelineModel || !window.RichTimeline.accepts(request.model, payload)) continue;
    if (!request.turnId && payload.status === "queued" && !payload.supersedesTurnId) {
      request.turnId = payload.turnId;
    }
    if (request.turnId === payload.turnId || request.turnId === payload.supersedesTurnId) {
      window.RichTimeline.onTurnStatus(request.model, payload);
      if (payload.supersedesTurnId) request.turnId = payload.turnId;
      break;
    }
  }
  if (!["queued", "working", "recovering"].includes(payload.status)) waitHistory.delete(payload.turnId);

  if (openingThread && window.RichTimeline.accepts(openingThread.previousModel, payload)) {
    window.RichTimeline.onTurnStatus(openingThread.previousModel, payload);
    if (![...openingThread.previousModel.turns.values()].some(t => t.live)) openingThread.stopError = null;
    syncComposerMode();
    renderWaitBand();
  }
  const pendingId = timelineModel.pendingUser[0];
  const r = window.RichTimeline.onTurnStatus(timelineModel, payload);
  if (r.rejected) return;
  const request = pendingSends.get(pendingId);
  if (request && (payload.status === "queued" || payload.status === "working") &&
      !timelineModel.pendingUser.includes(pendingId)) request.turnId = payload.turnId;
  // A pressed button's send has no bubble to re-key (finding 14), so its turn is the next one
  // this thread queues.
  if (!request && payload.status === "queued" && !payload.supersedesTurnId) {
    const pressed = [...pendingSends.values()].find((r) => r.pressed && !r.turnId && r.model === timelineModel);
    if (pressed) pressed.turnId = payload.turnId;
  }
  if (payload.supersedesTurnId) {
    for (const pending of pendingSends.values()) {
      if (pending.turnId === payload.supersedesTurnId) pending.turnId = payload.turnId;
    }
    waitHistory.delete(payload.supersedesTurnId);
  }

  // The waiting state (see THE WAITING STATE above). Placed after the fence, so the band on
  // screen can only ever describe the turn of the thread on screen.
  const previousWaitStatus = waitTurn && waitTurn.status;
  syncWaitBand(payload);
  if (payload.status === "recovering" && previousWaitStatus !== "recovering") {
    announce("Rich is picking this back up.");
  }

  // The composer has two modes (§9.1/§9.2) and this is the authoritative signal for which
  // one it is in — not a timer, not the absence of events.
  syncComposerMode();

  // §18: "announce `Rich started working` once".
  if (payload.status === "working" && !timelineModel.announcedWorking.has(payload.turnId)) {
    timelineModel.announcedWorking.add(payload.turnId);
    announce("Rich started working");
  }
  // Round 70: the line above the message box follows the last turn (Rich came back with his
  // questions, or the user answered).
  paintVoiceHint();
  if (payload.status === "completed" || payload.status === "failed" || payload.status === "stopped") {
    // THE BOUNDARY, AS THE MODEL SEES IT. A notice held mid-turn (background-work spec §3.5)
    // was only ever flushed from `rich://turn-completed`, and the spine emits that BEFORE this
    // terminal status (`spine.rs`: `TurnCompleted`, then `emit_live(TurnStatus)`), so the turn
    // still read as live there, the flush declined, and the notice waited for the NEXT
    // boundary: his next answer, or voice going quiet. Measured in the browser harness on
    // 2026-09-27: at `turn-completed` `anyLiveTurn()` was true with one notice held; at this
    // status it was false, and nothing flushed. A stopped or failed turn never flushed at all.
    // Flushed here, where the turn is over by the model's own account; `flushWorkNotices`
    // re-checks the calm itself, so another live turn still holds it.
    flushWorkNotices();
    // Round 70: a turn that ended may be Rich saying he is reading up (the tools note).
    maybeOfferTools(false);
    // §6.4: "Collapse the working transcript after a short settling transition."
    // 180ms — inside §17.4's allowed 150–220ms band — and skipped entirely under reduced
    // motion, where the collapse is immediate rather than transitioned.
    const settle = window.matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 180;
    window.setTimeout(() => {
      // Only if the CEO has not opened it himself in the meantime.
      if (!timelineModel.settled.has(payload.turnId)) {
        timelineModel.settled.add(payload.turnId);
        timelineModel.expanded.delete(payload.turnId);
        scheduleRender();
      }
    }, settle);
    const t = timelineModel.turns.get(payload.turnId);
    const row = t ? window.RichTimeline.durationRow(t, Date.now()) : null;
    // A line Rich raised himself (a switch, a fast-usage alert) is its own turn, completed
    // as it is written, and may arrive while his reply is still being worked on. Its text was
    // announced by `message-completed`; "Rich finished" would be false beside a running turn.
    const proactive = [...timelineModel.items.values()].some((i) => i.turnId === payload.turnId && i.phase === "proactive");
    if (!proactive) announce(
      payload.status === "completed"
        ? "Rich finished. " + (row ? row.label : "")
        : payload.status === "stopped"
          ? // The row's own words, so the announcement and the screen say the same thing —
            // including the attribution. "Rich stopped before finishing" would be wrong
            // here: he did not, the CEO did.
            row
            ? row.label
            : "You stopped it."
          : "Rich stopped before finishing."
    );
  }
  syncComposerMode();
  scheduleRender();
});

// **WHAT HE SAID, WHEN HE DID NOT SAY IT HERE** — Ray's candidate .13 defect R3.
//
// This window has always drawn the CEO's own sentence itself, optimistically, the instant he
// pressed Enter (`addPendingUserMessage`), so it never needed to be told. His phone is a second
// mouth and made that assumption false: a message typed there took **5.68 s** to reach this
// window — measured twice — and arrived in the same frame as Rich's finished answer, because
// the only thing that put it on screen was `turn-completed`'s reload. Mac to phone is 0.096 s.
//
// The handler is an UPSERT on the projection's own `{turnId}:user`, so for a message typed HERE
// it is a no-op: `turn-status: queued` has already adopted the optimistic bubble onto that exact
// id. One sentence, one row, live and after a reload.
Bridge.listen("rich://ceo-message", ({ payload }) => {
  updateCachedThread("onCeoMessage", payload);
  const r = window.RichTimeline.onCeoMessage(timelineModel, payload);
  if (r.rejected) return;
  releaseQuestionPointer();
  // §18: a message that appeared on this screen without him typing it is a change a screen
  // reader has no other way to learn about. His own optimistic bubble is not announced twice —
  // that path returns `structural: false` and never reaches here.
  if (r.structural) {
    announce("You said: " + payload.text);
    scheduleRender();
  }
});

Bridge.listen("rich://message-started", ({ payload }) => {
  updateCachedThread("onMessageStarted", payload);
  const r = window.RichTimeline.onMessageStarted(timelineModel, payload);
  if (r.rejected) return;
  // "Writing the reply" is the ONLY thing this event licenses. `phase` is `unknown` on every
  // message this runtime emits, so naming a kind of writing would be inventing one.
  noteTurnSignal(payload.turnId, "Writing the reply");
  if (r.structural) scheduleRender();
});

Bridge.listen("rich://message-delta", ({ payload }) => {
  updateCachedThread("onMessageDelta", payload);
  const r = window.RichTimeline.onMessageDelta(timelineModel, payload);
  if (r.rejected) return;
  noteTurnSignal(payload.turnId, "Writing the reply");
  if (r.structural) scheduleRender();
  else if (r.textOnly) scheduleProse(r.textOnly);
});

Bridge.listen("rich://message-completed", ({ payload }) => {
  updateCachedThread("onMessageCompleted", payload);
  const r = window.RichTimeline.onMessageCompleted(timelineModel, payload);
  if (r.rejected) return;
  // A signal with NO new description: this closes one run of prose, and whether more
  // writing follows is not knowable from here, so the band keeps the last thing it could
  // honestly say and only moves its clock.
  noteTurnSignal(payload.turnId, null);
  if (r.structural) scheduleRender();
  else if (r.textOnly) scheduleProse(r.textOnly);
  // §18: "announce meaningful commentary when it completes, not every token." Every run is
  // "meaningful" here because none of them can be told apart — see timeline.js's header.
  if (payload.text) announce(payload.text);
});

const spokenQuestionIds=new Set();
Bridge.listen("rich://question-upserted", ({payload}) => {
  updateCachedThread("onActivityUpserted",payload);
  const result=window.RichTimeline.onActivityUpserted(timelineModel,payload);
  if(!result.rejected) {
    scheduleRender();
    if(voiceInThisChat() && !window.RichMeetingNotes?.recording?.() && !silentMeetingReplies.has(payload.turnId) && payload.question?.state==="open" && !spokenQuestionIds.has(payload.id)) {
      spokenQuestionIds.add(payload.id);
      Bridge.invoke("voice_speak_delta",{text:payload.text}).then(()=>Bridge.invoke("voice_speak_end")).catch(()=>{});
    }
  }
  document.dispatchEvent(new Event("richos-questions-changed"));
});

// A file Rich or Stu just put in front of the user (`rich_files_host.rs`): its card shows now,
// not at the next reload.
Bridge.listen("rich://rich-file", ({ payload }) => {
  updateCachedThread("onActivityUpserted", payload);
  const result = window.RichTimeline.onActivityUpserted(timelineModel, payload);
  if (result.rejected) return;
  // It rises into place once, as it arrives (`rich-files.js`); a reload draws it still. Rich's
  // save of the user's instructions comes the same way, its rules arriving one by one
  // (`your-instructions.js`).
  if (payload && payload.kind === "instructions_saved") {
    if (window.RichYourInstructions) window.RichYourInstructions.arrived(payload.id);
  } else if (window.RichFiles && payload) window.RichFiles.arrived(payload.file && payload.file.id ? payload.file.id : payload.id);
  scheduleRender();
});

// The Git name card (round 41 piece 2): asked by the team's first save, or answered, now.
Bridge.listen("rich://git-name", ({ payload }) => {
  updateCachedThread("onActivityUpserted", payload);
  const result = window.RichTimeline.onActivityUpserted(timelineModel, payload);
  if (!result.rejected) scheduleRender();
  document.dispatchEvent(new Event("richos-questions-changed"));
});

Bridge.listen("rich://activity-upserted", ({ payload }) => {
  updateCachedThread("onActivityUpserted", payload);
  const r = window.RichTimeline.onActivityUpserted(timelineModel, payload);
  if (r.rejected) return;
  // `summary` is written in Rust (`machinery.rs`) and relayed VERBATIM. Nothing here
  // composes, shortens or interprets it, and an activity row without one contributes its
  // instant only — a signal the band can time but not describe.
  //
  // The pace is read FIRST (see THE PACED BAR) so the single repaint below carries the
  // sentence and the bar that belongs to it together, rather than a bar one frame behind.
  notePacedActivity(payload);
  if (waitTurn && payload.measuredMinMs && payload.summary) {
    const key = JSON.stringify([payload.id, payload.state, payload.summary]);
    if (!waitTurn.activityAnnouncements.has(key)) {
      waitTurn.activityAnnouncements.add(key);
      announce(payload.summary);
    }
  }
  noteTurnSignal(payload.turnId, typeof payload.summary === "string" && payload.summary.trim() ? payload.summary.trim() : null);
  scheduleRender();
});

// §7 — a delegated AI worker, live. Until 2026-08-29 this event was deferred in the emitter
// and had no listener here, so a delegation reached the screen only through a `get_timeline`
// snapshot and read as a nameless "Worked" row for the rest of the turn. The payload is the
// same `worker_activity` item a reload projects, under the same id, so this upsert and the
// snapshot cannot disagree.
Bridge.listen("rich://worker-upserted", ({ payload }) => {
  const r = window.RichTimeline.onWorkerUpserted(timelineModel, payload);
  if (r.rejected) return;
  // Timed, not described. A worker row carries a NAME, and "Sage" on its own says nothing a
  // CEO can use, while any sentence built around it would be composed here rather than
  // observed. The chip below the composer is where a delegation gets its words.
  noteTurnSignal(payload.turnId, null);
  scheduleRender();
  // §7.2's inspector is open on a worker whose state just moved — repaint it from the row
  // that just arrived, or it would keep showing the state it was opened at.
  refreshOpenWorkerInspector(payload);
});

Bridge.listen("rich://thread-summary-updated", ({ payload }) => {
  // The native chat-list observer publishes the refreshed rail for this event.
  if (Bridge.isMock && payload.threadId) refreshNavigation();
});

// ---------------------------------------------------------------------------------------
// The four ORIGINAL events (app/STREAMING.md). Unchanged on the wire, and no longer the
// render path — see the block header above. `turn-completed` still triggers the
// reconciliation reload, which is what makes a missed live event self-heal (§13: "missed
// stream events recover from the durable snapshot").
// ---------------------------------------------------------------------------------------
Bridge.listen("rich://turn-started", ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  pollWorkerStatus();
});

Bridge.listen("rich://turn-completed", ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  drillItems = [];
  renderDrillChip();
  loadTimeline();
  // THE BOUNDARY (background-work spec §3.5). Anything a background assignment said while
  // he was mid-sentence has been waiting for exactly this moment; and the durable read
  // picks up anything that landed while this window was not the one listening.
  flushWorkNotices();
  drainWorkNotices();
});

// A company Rich added during his turn (`add_company`) is adopted by the app when the turn ends
// (`main.rs` `adopt_companies_added_during_the_turn`): the rail and the company setting redraw.
Bridge.listen("rich://companies-changed", async () => {
  await refreshEntityChoice();
  refreshCompanySetting();
  await refreshNavigation();
});

Bridge.listen("rich://turn-error", ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  drillItems = [];
  renderDrillChip();
  // The typed family already carried `turn-status: failed`, which is what draws the failure
  // treatment. This reload reconciles the partial text that streamed before the failure —
  // already durable in the ledger.
  loadTimeline();
});

// The real proactive-attention seam: Rich raised a Tier 1/2 message via the backend seam
// (`raise_proactive_message`, spine.rs `raise_proactive`). A proactive turn is written
// atomically and is the ONE phase that is real — `phase: "proactive"` — so a reload is all
// this needs; `timeline.js` renders the "reached out" treatment from the phase itself.
Bridge.listen("rich://proactive-message", async ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  await loadTimeline();
  // Round 70: Rich coming back by himself with his onboarding questions brings the line above
  // the message box.
  paintVoiceHint();
});
Bridge.listen("rich://mock-proactive", ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  loadTimeline();
});

// Provider callbacks and saved work receipts have different meanings. Neither a
// run ending nor a recorded start is presented as verified task completion.
async function pollWorkerStatus() {
  const thread = activeThreadId;
  const ticket = ++workStatusRead;
  const current = () => ticket === workStatusRead && thread === activeThreadId;
  try {
    const status = await Bridge.invoke("get_worker_status", {threadId: thread});
    if (!current()) return;
    drillItems = status.items || [];
    workerCounts = {
      active: typeof status.active === "number" ? status.active : 0,
      livenessUnknown: typeof status.liveness_unknown === "number" ? status.liveness_unknown : 0,
    };
  } catch (_e) {
    if (!current()) return;
    drillItems = [];
    workerCounts = { active: 0, livenessUnknown: 0 };
  }
  if (thread) {
    try {
      const summary = await Bridge.invoke("get_work_status", {threadId: thread});
      if (!current()) return;
      savedWork = summary;
    } catch (error) {
      if (!current()) return;
      // **A READ THAT FAILS KEEPS WHAT THIS CONVERSATION LAST READ** (hunt 57, finding 12,
      // 2026-10-15). `get_work_status` refuses while Rich's session is being started ("Work
      // status is changing. Please try again.") and while another conversation is working, and
      // nightly 57 printed that refusal as "Saved work unavailable" under the very first
      // conversation of a fresh install, where nothing has been saved. `openThread` empties
      // `savedWork` on every switch, so what is kept is only ever this conversation's own last
      // reading: nothing at all for a new one. The reason stays for Technical view.
      savedWork = {items: savedWork.items || [], omitted: savedWork.omitted || 0, error: String(error)};
    }
    // The ASSIGNMENTS he gave — a different thing from the receipts above, and the only
    // surface that can show background work at all. `get_worker_status` returns an empty
    // view whenever no turn is open on the thread, which is the entire window background
    // work lives in (background-work spec §7's observability note).
    try {
      const view = await Bridge.invoke("get_assignments", {threadId: thread});
      if (!current()) return;
      assignments = {rows: view.assignments || []};
      window.RichVisionGuide?.restore?.(thread, assignments.rows);
      // §58: a QUESTION of his that is still being answered puts a live "checking" or
      // "investigating" timer beside the reply he already got. The register is the only
      // thing that knows, and this read already runs every three seconds — so the timer
      // appears and disappears with the record rather than with anything this file guesses.
      window.RichTimeline.setQuestionsInFlight(timelineModel, assignments.rows, thread);
      // §56: a job waiting for the screen says so on the line of the turn that gave it.
      window.RichTimeline.setScreenWaits(timelineModel, assignments.rows, thread);
      startOrStopTimer();
      scheduleRender();
    } catch (error) {
      if (!current()) return;
      assignments = {rows: [], error: String(error)};
    }
  }
  try {
    const activity = thread ? await Bridge.invoke("claude_quota_activity", {threadId: thread}) : {held: [], released: []};
    if (!current()) return;
    quotaActivity = activity;
  } catch (_) { if (!current()) return; quotaActivity = {held: [], released: [], error: true}; }
  renderDrillChip();
  if (!slideoverEl.hidden) renderSlideOver();
}
window.setInterval(async () => {
  if (workStatusBusy || !activeThreadId || mainView !== "conversation" || document.hidden) return;
  workStatusBusy = true;
  try { await pollWorkerStatus(); } finally { workStatusBusy = false; }
}, 3000);

/// **A COUNTED NOUN, PLURALIZED BY ITS COUNT — one rule, used by every part of the chip.**
///
/// Ray's candidate-.11 defect 1.2: the status line he reads most often said **"1 saved work
/// records"** (§1.2, screenshots 06 and 08). Three of this chip's parts already chose their
/// noun from their own count, inline; the fourth did not, and a rule copied three times is a
/// rule with a fourth site nobody wrote. So it is a function, and the chip has no other way to
/// print a count.
///
/// `${n} working`, `${n} done` and `${n} I can't see` take no noun at all and are left alone:
/// they are adjectival and read correctly at any count.
function counted(n, singular, plural) {
  return `${n} ${n === 1 ? singular : plural}`;
}

// The agents this conversation has working, as the chip last counted them (`renderDrillChip`).
let quotaWorking = 0;
const quotaChecks = new Map();
Bridge.listen("rich://quota-check", ({ payload }) => {
  if (payload.label) quotaChecks.set(payload.threadId, payload.label);
  else quotaChecks.delete(payload.threadId);
  if (payload.threadId === activeThreadId) renderQuotaWorkStatus();
});
function renderQuotaWorkStatus() {
  const status = el("quota-work-status");
  if (deferWhilePressed(status, renderQuotaWorkStatus)) return;
  if (!status) return; // A pending read can finish after this document has been replaced.
  if (balancePaused()) { status.hidden = true; return; }
  const checking = quotaChecks.get(activeThreadId);
  if (checking) {
    status.hidden = false;
    status.dataset.state = "working";
    status.textContent = `Checking usage for ${checking}.`;
    return;
  }
  const n = (quotaActivity.held || []).filter(row => row.kind === "agent").length;
  // Round 16's working row: with two or more Claude accounts, the agents working say which
  // account they are working on ("3 agents working on Work"). `account` is set only then.
  const on = !n && quotaWorking && quotaActivity.account ? quotaActivity.account : null;
  status.hidden = !n && !on;
  status.dataset.state = n ? "paused" : on ? "working" : "";
  status.textContent = n ? counted(n, "agent", "agents") + " paused" + (techyOn() ? " for the quota" : ". Their work is saved.")
    : on ? counted(quotaWorking, "agent", "agents") + " working on " + on : "";
  // The band carries the resume time for everyone. Older bridges may only supply quota activity.
  if (n && !threadRow(activeThreadId)?.chat?.paused && quotaActivity.resumesAt) {
    const time = new Date(quotaActivity.resumesAt).toLocaleTimeString("en-US", {hour: "numeric", minute: "2-digit"}).toLowerCase();
    status.textContent += techyOn() ? " · can resume just after " + time : " Continues by itself at about " + time + ".";
  }
}

function renderDrillChip() {
  // Updating the count can resize the chip out from under the pointer.
  if (deferWhilePressed(drillChipEl, renderDrillChip)) return;
  // Keep the provider's counts, then separate agents with an observed live pause.
  // A quota threshold alone is never evidence that an agent has paused.
  const heldAgents = (quotaActivity.held || []).filter(row => row.kind === "agent");
  const heldIds = new Set(heldAgents.map(row => row.id));
  const observedActiveHeld = new Set(drillItems.filter(item => item.state === "active" && heldIds.has(item.agent_id)).map(item => item.agent_id)).size;
  const active = Math.max(0, workerCounts.active - observedActiveHeld);
  const observedUnknownHeld = new Set(drillItems.filter(item => item.state === "unknown" && heldIds.has(item.agent_id)).map(item => item.agent_id)).size;
  const unknown = Math.max(0, workerCounts.livenessUnknown - observedUnknownHeld);
  const done = drillItems.filter((i) => i.state === "done").length;
  const parts = [];
  const paused = balancePaused();
  if (active) parts.push(`${active} ${paused ? "paused" : "working"}`);
  if (heldAgents.length) parts.push(`${heldAgents.length} paused`);
  quotaWorking = active;
  renderQuotaWorkStatus();
  if (done) parts.push(`${done} done`);
  // "Team jobs", never "saved work records" (hunt 57, finding 11): each saved record is one job
  // handed to a teammate, and a business owner has no use for the word "record".
  if (savedWork.items?.length) parts.push(counted(savedWork.items.length, "team job", "team jobs"));
  // A read that failed is not on this line (hunt 57, finding 12): it keeps the last reading,
  // and the reason is shown under Technical view in the panel this line opens.
  // Keep the work pane reachable for the open states Stu reports.
  const rows = assignments.rows || [];
  const awaiting = rows.filter((row) => row.state === "blocked").length;
  // **A JOB THAT HAS BEEN WRITTEN DOWN IS NOT RUNNING**, and this chip said it was. The line
  // here counted `["registered", "preparing", "running"]` together and printed
  // "N assignments running" — so the instant an assignment was registered, before a workspace
  // existed and before anything had been dispatched, his chip claimed work was under way.
  //
  // That is Ray's row 2 on the UI side: "Rich tells him a job is running when it has already
  // failed ... a CEO who reads the first answer and looks away has been told something false."
  // `AssignmentState`'s own doc comments are precise about the difference and `work-summary.js`
  // has always relayed them precisely — `registered` is "Written down. Nothing has been
  // prepared yet.", `preparing` is "Getting ready to start.", `running` is "Running." The
  // chip was the one surface that flattened three states into the strongest of the three.
  //
  // `running` now means what it says on the backend too: it is written once the back end's own
  // stream proves the turn was taken, rather than at dispatch. So "starting" covers exactly the
  // two states where the job exists and nothing has yet proved it is under way, and neither
  // count is ever folded into the other.
  //
  // THE NOUN STAYS on both, because `${active} working` two parts up is about WORKERS: a chip
  // reading "2 working · 3 running" would be two different things counted in the same voice.
  // **AND `waiting-for-screen` GETS ITS OWN COUNT, OR THE PANE BECOMES UNREACHABLE.** CEO §56
  // added a first-class state for work that is waiting on the Mac being unlocked. It is
  // `is_open` in `AssignmentState` and deliberately NOT `awaits_his_word` — it resolves itself,
  // and "waiting for you" would be the nag §56 was given to avoid. So it appears in neither
  // the blocked count above nor the two counts below, and an assignment in that state was his ONLY
  // open work would leave `parts` empty, hide the chip, and take the assignments pane with it —
  // no chip, no pane, no way to see the work at all. Raised by `echo-opus-screenwait1` as
  // `esc-20260918T114550Z-64ae379a`.
  //
  // ITS OWN WORD, NEVER FOLDED INTO "running", for the same reason `registered` is not:
  // "waiting for the screen" is the truth and it is the one thing that tells him why nothing is
  // moving. `work-summary.js` already carries the sentence for the row itself ("Waiting for the
  // screen to unlock. I'll carry on the moment it's back."); this is the count that gets him to
  // it. **MOST STUCK FIRST** is the order: his decision, then a wait that clears itself, then
  // what is starting, then what is running.
  const forScreen = rows.filter((row) => row.state === "waiting-for-screen").length;
  const forQuota = rows.filter((row) => row.state === "waiting-for-quota").length;
  // **HELD IS NOT STARTING** (nightly 48's walk, D26): a job held until a sign-in or the work
  // connection comes back is `registered` like one about to start, and the line read
  // "2 assignments starting" under the notice saying neither had started. The shell says which
  // are held (`held`, `WorkHost::held_on`); they wait to start, and clear by themselves.
  const notStarted = (row) => row.state === "registered" || row.state === "preparing";
  const held = rows.filter((row) => row.held && notStarted(row)).length;
  const starting = rows.filter((row) => !row.held && notStarted(row)).length;
  const running = rows.filter((row) => row.state === "running").length;
  if (forScreen) parts.push(counted(forScreen, "assignment", "assignments") + " waiting for the screen");
  if (forQuota) parts.push(counted(forQuota, "assignment", "assignments") + " waiting to continue");
  if (held) parts.push(counted(held, "assignment", "assignments") + " waiting to start");
  if (starting) parts.push(counted(starting, "assignment", "assignments") + (paused ? " paused" : " starting"));
  if (awaiting) parts.push(`${awaiting} waiting for you`);
  if (running) parts.push(counted(running, "assignment", "assignments") + (paused ? " paused" : " running"));
  // Plain language for the state the design calls `not_found`. "1 unknown" reads like an
  // error code; this says what actually happened.
  if (unknown) parts.push(`${unknown} I can't see`);
  if (!parts.length) {
    drillChipEl.hidden = true;
    drillChipEl.replaceChildren();
    keepComposerTip(null);
    return;
  }
  let chip = drillChipEl.firstElementChild;
  if (!chip) {
    chip = document.createElement("button");
    chip.type = "button";
    chip.className = "drill-chip";
    chip.dataset.tip = "Open the work summary";
    chip.addEventListener("click", openSlideOver);
    drillChipEl.appendChild(chip);
  }
  // Round 51 (his note: "remove '...' in front of '64 team jobs'"): the parts alone, now that
  // the line sits in the box's row.
  chip.textContent = parts.join(" · ");
  chip.setAttribute("aria-label", parts.join(", ") + ". Open the work summary.");
  drillChipEl.hidden = false;
  keepComposerTip(chip);
}

Bridge.listen("rich://mock-worker-status", ({ payload }) => {
  if (payload.threadId !== activeThreadId) return;
  drillItems = payload.items || [];
  renderDrillChip();
});

// ---------------------------------------------------------------------------------------
// Slide-over — read-only, summoned, never resident (§3.2)
// ---------------------------------------------------------------------------------------
function openSlideOver() {
  window.RichProfile.close({ instant: true, keepFocus: true });
  // Two panes never own the screen at once (§7.2's pane is a sibling, not a second modal).
  closeWorkerInspector();
  // Nor does the Output panel (output side-panel PRD §6.1, "the same courtesy both ways"):
  // opening it closes this slide-over (its `onOpen` below), and this closes it. Without this
  // line Under the hood, where every Approve lives, opened OVER the panel and cut its head to
  // "OUTPU" (walk 38, D7). `close` repaints both Output buttons unpressed; focus stays with the
  // chip he pressed.
  if (window.RichOutput && window.RichOutput.isOpen()) window.RichOutput.close({ keepFocus: true });
  renderSlideOver();
  slideoverEl.hidden = false;
  slideoverBackdrop.hidden = false;
}
function renderSlideOver() {
  if (deferWhilePressed(slideoverBody, renderSlideOver)) return;
  const focused = slideoverBody.contains(document.activeElement) && document.activeElement.dataset.assignment;
  slideoverBody.innerHTML = "";
  const held = (quotaActivity.held || []).filter(row => row.kind === "agent");
  const items = drillItems.map(item => held.some(row => row.id === item.agent_id) && item.state !== "done" ? {...item, state: "paused"} : item);
  for (const record of held) {
    if (!items.some(item => item.agent_id === record.id)) items.push({label: record.name, state: "paused"});
  }
  for (const item of items) {
    const row = document.createElement("div");
    row.className = "slide-item slide-item--" + item.state;
    // `unknown` is a real state from `worker_status.rs` (an open run whose host liveness
    // could not be established) and had no marker here at all, so it fell through to the
    // same filled dot as `active` — reading as "running". `needs_you` is gone: nothing can
    // produce it.
    const marker = { active: "●", done: "○", unknown: "◇", paused: "Ⅱ" }[item.state] || "·";
    row.textContent = `${marker} ${item.label}${item.state === "paused" ? " · paused" : ""}`;
    slideoverBody.appendChild(row);
  }
  window.RichWorkSummary.render(savedWork, slideoverBody, {technical: techyOn()});
  // The assignments, with their own stop control (background-work spec §4.2: "where the
  // work is already visible"). Rendered after the receipts because a receipt is evidence
  // and an assignment is a thing he can still act on.
  window.RichWorkSummary.renderAssignments(assignments, slideoverBody, stopAssignment, {technical: techyOn()});
  if (focused) slideoverBody.querySelector('[data-assignment="' + CSS.escape(focused) + '"]')?.focus({ preventScroll: true });
}

/// **Stop ONE assignment.** Not `stop_turn` — that stays the conversation's, which is what
/// the CEO chose on 2026-09-17 ("OK, go with recommended", background-work spec §4.2).
///
/// The refusal path says so plainly rather than silently doing nothing: an assignment that
/// has already stopped is a real answer, not an error to swallow.
async function stopAssignment(assignmentId) {
  if (!activeThreadId) return;
  try {
    await Bridge.invoke("stop_assignment", {threadId: activeThreadId, assignmentId});
  } catch (error) {
    receiveWorkNotice(String(error));
  }
  await pollWorkerStatus();
  if (!slideoverEl.hidden) renderSlideOver();
}
function closeSlideOver() {
  slideoverEl.hidden = true;
  slideoverBackdrop.hidden = true;
}
el("slideover-close").addEventListener("click", closeSlideOver);
slideoverBackdrop.addEventListener("click", closeSlideOver);

// ---------------------------------------------------------------------------------------
// THE WORKER INSPECTOR (§7.2) — a sibling pane, read-only, with a durable width
//
// It is NOT the "Under the hood" slide-over above. That one is a summoned overlay over the
// engine's task log; this is a docked pane about ONE delegated worker, opened from a chip in
// the timeline. They coexist deliberately and never both own the screen: opening either
// closes the other.
//
// READ-ONLY IS THE BOUNDARY. Every control §7.2 forbids is a business action, and R2
// business-action governance is deferred to V2 by CEO decision for v1 and all 1.x. The only
// interactive elements in this pane are Close and the one chronology disclosure.
// ---------------------------------------------------------------------------------------

const inspectorEl = el("inspector");
const inspectorScrim = el("inspector-scrim");
const inspectorBody = el("inspector-body");
const inspectorTitle = el("inspector-title");
const inspectorResizer = el("inspector-resizer");

let openWorker = null; // the WorkerActivityItem payload currently shown, or null
let inspectorChronOpen = false;
let inspectorReturnFocus = null;

const INSPECTOR_MIN = 280;
const INSPECTOR_MAX = 520;
const INSPECTOR_DEFAULT = 336;
let inspectorWidth = INSPECTOR_DEFAULT;

function applyInspectorWidth(px) {
  inspectorWidth = Math.max(INSPECTOR_MIN, Math.min(INSPECTOR_MAX, Math.round(px)));
  document.documentElement.style.setProperty("--inspector-width", inspectorWidth + "px");
  inspectorResizer.setAttribute("aria-valuenow", String(inspectorWidth));
}

async function persistInspectorWidth() {
  // The store returns the width it ACCEPTED (clamped in Rust, nav.rs). Render that, so the
  // pane and the durable file can never disagree — the same contract the rail has.
  const accepted = await invokeQuiet("set_inspector_width", { width: inspectorWidth });
  if (typeof accepted === "number") applyInspectorWidth(accepted);
}

function renderInspector() {
  if (deferWhilePressed(inspectorBody, renderInspector)) return;
  const focused = document.activeElement.id === "insp-chron-toggle";
  inspectorBody.innerHTML = "";
  if (!openWorker) return;
  inspectorTitle.textContent = window.RichTimeline.workerDisplayName(openWorker);
  inspectorBody.appendChild(
    window.RichTimeline.renderWorkerInspector(openWorker, {
      chronologyOpen: inspectorChronOpen,
      toggleChronology: () => {
        inspectorChronOpen = !inspectorChronOpen;
        renderInspector();
        const again = el("insp-chron-toggle");
        if (again) again.focus({ preventScroll: true });
      },
    })
  );
  if (focused) el("insp-chron-toggle")?.focus({ preventScroll: true });
}

/// A live `rich://worker-upserted` arrived for the worker whose pane is OPEN — repaint it.
///
/// Without this the pane keeps rendering the `WorkerActivityItem` it was opened with, so a
/// run that ends while the CEO is reading its detail still reads `Working` in the pane and
/// `Ended` on the chip behind it. Keyed on `agentId`, which is the join key everywhere else
/// too; a row for any other worker is ignored rather than swapped in.
function refreshOpenWorkerInspector(payload) {
  if (!openWorker || !payload || !payload.worker) return;
  if (payload.worker.agentId !== openWorker.agentId) return;
  openWorker = payload.worker;
  renderInspector();
}

function openWorkerInspector(worker) {
  window.RichProfile.close({ instant: true, keepFocus: true });
  closeSlideOver();
  // One right-hand pane at a time (output side-panel PRD §6.1): the Output panel gives way.
  if (window.RichOutput) window.RichOutput.close({ keepFocus: true });
  // The chip that OWNS this worker, derived from the worker itself rather than read off
  // `document.activeElement`. Measured, not assumed: clicking a button on macOS/WebKit does
  // not focus it, so activeElement at this moment is `body` and the id is the empty string —
  // and Escape would have dropped focus to the top of the document instead of returning it.
  inspectorReturnFocus = "chip:" + worker.agentId;
  openWorker = worker;
  inspectorEl.hidden = false;
  inspectorScrim.hidden = isWide(); // a scrim only where the pane OVERLAYS (§20)
  document.body.classList.add("inspector-open");
  renderInspector();
  markSelectedChip();
  // §18: focus moves into the pane so a keyboard user is not left behind the timeline.
  inspectorBody.focus({ preventScroll: true });
  announce(
    window.RichTimeline.workerDisplayName(worker) +
      " details, " +
      window.RichTimeline.workerStateSpec(worker.state).label
  );
}

function closeWorkerInspector() {
  if (inspectorEl.hidden) return;
  openWorker = null;
  inspectorEl.hidden = true;
  inspectorScrim.hidden = true;
  document.body.classList.remove("inspector-open");
  inspectorBody.innerHTML = "";
  markSelectedChip();
  // §18: "Escape closes overlays and inspector detail" — and focus returns where it was.
  const back = inspectorReturnFocus && messagesEl.querySelector('[id="' + inspectorReturnFocus.replace(/(["\\])/g, "\\$1") + '"]');
  // The chip may legitimately be gone — a reload, a collapse, a thread switch. Falling back
  // to the conversation keeps focus inside the reading region rather than at the document
  // top (§18: "focus remains stable during streaming and collapse transitions").
  if (back) back.focus({ preventScroll: true });
  else conversationEl.focus({ preventScroll: true });
  inspectorReturnFocus = null;
}

/// The open chip carries `is-selected` — §18 requires the current item be identifiable
/// without relying on the pane alone.
function markSelectedChip() {
  for (const chip of messagesEl.querySelectorAll(".tl-chip")) {
    const on = !!openWorker && chip.dataset.agentId === openWorker.agentId;
    chip.classList.toggle("is-selected", on);
    if (on) chip.setAttribute("aria-current", "true");
    else chip.removeAttribute("aria-current");
  }
}

el("inspector-close").addEventListener("click", closeWorkerInspector);
inspectorScrim.addEventListener("click", closeWorkerInspector);

// The draggable divider (§7.2, §2.1). Keyboard-operable too — §18 requires every function
// to work without a pointer, and a divider that only responds to a mouse is a function that
// does not.
inspectorResizer.addEventListener("pointerdown", (e) => {
  e.preventDefault();
  const startX = e.clientX;
  const startW = inspectorWidth;
  const onMove = (ev) => applyInspectorWidth(startW - (ev.clientX - startX));
  const onUp = () => {
    window.removeEventListener("pointermove", onMove);
    window.removeEventListener("pointerup", onUp);
    persistInspectorWidth();
  };
  window.addEventListener("pointermove", onMove);
  window.addEventListener("pointerup", onUp);
});

inspectorResizer.addEventListener("keydown", (e) => {
  const step = e.shiftKey ? 32 : 8;
  if (e.key === "ArrowLeft") applyInspectorWidth(inspectorWidth + step);
  else if (e.key === "ArrowRight") applyInspectorWidth(inspectorWidth - step);
  else return;
  e.preventDefault();
  persistInspectorWidth();
});

// ---------------------------------------------------------------------------------------
// Voice mode — a mode of the same conversation, never a separate call screen (§4)
//
// Wired to the real pipeline in app/crates/richos-voice (2026-08-24). Contract:
//   INVOKE  start_voice_capture / stop_voice_capture / voice_barge_in
//           voice_turn_started / voice_speak_delta / voice_speak_end / voice_turn_ended
//   LISTEN  rich://voice-state      { state, level, bargeInArmed, noAudio, input, otherInputs, at }
//           rich://voice-transcript { text, durationMs, latencyMs, at }
//           rich://voice-error      { message, at }
//           rich://voice-notice     { message, at }   voice WORKS, and chose something for him
//
// The panel's state is driven ONLY by rich://voice-state — never optimistically. The UX direction §4.1:
// "the CEO always knows whether the mic is hot ... the single most important voice-UX
// requirement" while AEC is missing. So the listening dot appears when the microphone is
// genuinely open and at no other moment; if the mic fails to open, the toggle stays OFF and
// Rich says so in his own words.
//
// Rich's reply is spoken by relaying the SAME rich:// stream the transcript renders from —
// additional listeners, registered here, so the render path above is untouched and TTS
// inherits the clean-output guarantee rather than re-deriving it.
// ---------------------------------------------------------------------------------------
const voiceLevelBars = voiceListeningEl ? voiceListeningEl.querySelectorAll(".voice-level i") : [];
const VOICE_BAR_HEIGHTS = [5, 10, 14, 8, 6]; // the resting profile already in style.css

function renderVoiceLevel(level) {
  const v = Math.max(0, Math.min(1, Number(level) || 0));
  for (let i = 0; i < voiceLevelBars.length; i++) {
    const bar = voiceLevelBars[i];
    // Real audio drives the meter, so the idle CSS pulse must stop — a meter that moves
    // when nothing is being said is the same lie as a fake listening dot.
    bar.style.animation = "none";
    bar.style.height = Math.round(VOICE_BAR_HEIGHTS[i] * (0.28 + 0.72 * v)) + "px";
    bar.style.opacity = (0.3 + 0.6 * v).toFixed(2);
  }
}

function renderVoiceState(state, noAudio) {
  // "hearing" and "thinking" both mean the mic is open and Rich is not talking, so both
  // render as listening — which is the truth the CEO needs.
  const speaking = state === "speaking";
  // Whether a background result may be said right now (background-work spec §3.5: never
  // mid-sentence, and never while he is speaking). Recorded here rather than inferred
  // elsewhere, because this is the one function that knows. "listening" is the resting
  // state — Rich silent, he silent, no turn — and the engine never reports "idle".
  voiceBusy = voiceMode && state !== "listening" && state !== "off";
  if (!voiceBusy) flushWorkNotices();
  // The mic is open and healthy but nothing has arrived for 3.008 s (noaudio.rs). It
  // REPLACES the listening row: "listening…" next to "I can't hear anything" is two claims
  // at once, and the level meter it sits beside is pinned at zero by definition. Rich
  // speaking always wins — he is never interrupted by this.
  const silent = !speaking && noAudio === true;
  voiceListeningEl.hidden = speaking || silent;
  voiceNoAudioEl.hidden = !silent;
  voiceSpeakingEl.hidden = !speaking;
}

/// WHICH INPUT IS SILENT, AND THE OTHERS. A Mac can have a video capture device as its input while a
/// microphone is connected beside it, and nothing on screen said so. Pressing another input's name
/// makes RichOS listen to it and tries again; the Mac's own sound setting is not touched.
function renderVoiceInputs(input, others) {
  voiceNoAudioLabel.textContent = noAudioLine(input);
  voiceInputsEl.replaceChildren(...(others || []).map((other) => {
    const use = document.createElement("button");
    use.type = "button";
    use.className = "voice-retry";
    use.textContent = "use " + other.name;
    use.addEventListener("click", () => retryVoice(other.id));
    return use;
  }));
}

function noAudioLine(input) {
  return input ? `I can't hear anything from ${input}. Check it isn't muted, then try again.` : NO_AUDIO_LINE;
}

// ---------------------------------------------------------------------------------------
// BACKGROUND WORK — the return path (the background-work spec, richos-hq
// docs/plans/background-work-spec-2026-09-17.md §3)
// ---------------------------------------------------------------------------------------
//
// §0 row 6: *"When a result lands, you are told the next time you are listening, never
// mid-sentence."*
//
// TWO HALVES, AND ONLY ONE OF THEM IS THIS EVENT. The durable half is the notice held on
// the assignment itself, which `take_work_notices` reads and marks — so a result that lands
// while he is away is found when he comes back, and survives a relaunch (§3.4). This lane
// is how it arrives when he IS here (§3.8's precedent, `rich://voice-notice`, which lands
// an out-of-turn line on the calm timeline today).
//
// HELD, NEVER DROPPED. A notice that arrives while a turn is running, or while voice mode
// is mid-sentence, waits for the boundary (§3.5). The wait is bounded by the same thing
// that ends a turn; nothing here times out and nothing discards.
let voiceBusy = false;
let heldWorkNotices = [];

/// Can a background result be said right now? A live turn or a live voice exchange means no.
function calmEnoughForANotice() {
  return !anyLiveTurn() && !voiceBusy;
}

/// Say one background result on the calm timeline, as an attributed local line — never as
/// Rich's own turn text, and never a stack trace (§3.3, §3.7).
///
/// `raisedAt` IS WHEN IT HAPPENED, NOT WHEN HE WAS TOLD, and carrying it is audit-7 row 9.
/// `PendingNotice` has always reported `raisedAtMs`; this file read `.text` and threw the rest
/// away, so `addLocalNotice` stamped `Date.now()` and put the card at the end of the thread.
/// After a relaunch that is wrong by however long the notice waited on disk: Ray watched two
/// failures raised at `08:13:10Z` and `08:14` come back, after the relaunch at `08:19:35Z`,
/// BELOW an answer given at about `08:16` — "his scrollback no longer matches the order of
/// events". Omitted (the live `rich://` lane, a relayed refusal) it still means now.
function sayWorkNotice(text, raisedAt, model = timelineModel) {
  if (!text) return;
  window.RichTimeline.addLocalNotice(model, text, typeof raisedAt === "number" ? raisedAt : Date.now());
  if (model === timelineModel) { followBottom = true; scheduleRender(); }
}

function flushWorkNotices() {

  if (!heldWorkNotices.length || !calmEnoughForANotice()) return;
  const pending = heldWorkNotices;
  heldWorkNotices = [];
  for (const held of pending) sayWorkNotice(held.text, held.raisedAt, held.model);
}

function receiveWorkNotice(text, raisedAt, model = timelineModel) {
  if (!text) return;
  // HELD WITH ITS OWN TIME. A notice that waits for a turn boundary can wait minutes, and
  // stamping it at the moment the boundary arrives would misplace it for the same reason the
  // relaunch did.
  if (!calmEnoughForANotice()) {
    heldWorkNotices.push({ text, raisedAt, model });
    return;
  }
  sayWorkNotice(text, raisedAt, model);
}

/// Everything he has not been told yet on this conversation. Called when a thread opens and
/// after a turn settles — **it is a read of a durable record, not a poll**: the backend
/// marks each notice delivered as it hands it over, so this can be called freely and he
/// still hears each one exactly once.
async function drainWorkNotices() {
  const threadId = activeThreadId;
  if (!threadId || timelineModel.threadId !== threadId) return;
  // Older hosts may still return notice prose. Only Rich's actual reply stream
  // belongs in the conversation; never turn that payload into his words.
  try { await Bridge.invoke("take_work_notices", {threadId}); }
  catch (_) { /* The durable intake retains observations for delivery. */ }
}

/// A line Rich says LOCALLY — a voice-mode failure he explains himself. Not a turn and not
/// evidence: it carries a synthetic turn id with no turn record, so it can never grow a
/// duration row claiming work that never happened.
///
/// `at` defaults to now, which is what every caller in the voice path means. A background
/// result handed over by `take_work_notices` passes its own `raisedAtMs` instead, so it lands
/// where it happened in his scrollback rather than under the newest answer (audit-7 row 9);
/// `timeline.js`'s `placeByTime` does the placing, and for a notice raised now it appends
/// exactly as it always did.
function richVoiceSays(text, at) {
  window.RichTimeline.addLocalNotice(timelineModel, text, typeof at === "number" ? at : Date.now());
  followBottom = true;
  scheduleRender();
}

/// Ask the backend whether voice can work here, and shape the surface to the answer.
///
/// **THE "ONE READ, AT LAUNCH" COMMENT THAT USED TO SIT HERE IS NOW FALSE, AND DELETING IT IS
/// PART OF THE CHANGE.** It said: *"Nothing installs a speech model while the app is running …
/// so re-asking would be a round trip that cannot change its answer."* That was true until
/// 2026-09-17. `provision_speech_model` installs one, from inside this window, while it is
/// open — so the answer CAN change, and this is called again the moment it does.
///
/// WHEN THE TALK BUTTON IS OFFERED, and the rule is the old one applied to a new fact. It was
/// "offer it only when speech can happen", whose REASON was that an affordance which is offered
/// and cannot work costs a demo. On a machine missing only the model the button now leads
/// somewhere real — a download, then speech — so the reason no longer applies there and the
/// button appears. On a machine with no decoder at all it still leads nowhere, and it is still
/// not offered.
///
/// THE GREETING'S VOICE INVITATION IS NOT WIDENED WITH IT. "You can type, or tap  to talk to
/// me" names a control and therefore promises it works; a machine that must first download half
/// a gigabyte does not get that sentence. `voiceAvailable` stays the strict answer for exactly
/// that reason.
async function refreshVoiceReadiness() {
  const r = await invokeQuiet("voice_readiness");
  voiceAvailable = !!(r && r.available === true);
  voiceState = (r && typeof r.state === "string") ? r.state : (voiceAvailable ? "ready" : "toolchain-missing");
  voiceModelOffer = (r && r.offer) || null;
  // NOT OFFERED, rather than offered-and-inert, for everything RichOS genuinely cannot fix.
  // `start_voice_capture` still refuses with Rich's own sentence for anything that reaches it
  // another way, so this is the affordance half of the fix and not the whole of it.
  // PRESENT-AND-EXPLAINED BEATS ABSENT, when RichOS knows why (nightly D3).
  //
  // `refused` is the state where the speech model on disk is not the model RichOS pinned —
  // different weights under the right name. The refusal itself is correct and is the best
  // failure in the product; what the CEO got was the talk control DISAPPEARING from the
  // window and from the accessibility tree, with the explanation living only in a log he
  // will never open. A capability that silently stops existing teaches him not to trust
  // what he can see.
  //
  // `reason` is already on this payload — `SttError::ToolchainRefused::ceo_message()`,
  // authored in richos-voice and relayed verbatim. The window composes nothing.
  //
  // EVERY OTHER UNAVAILABLE STATE IS STILL NOT OFFERED, unchanged: `toolchain-missing` is a
  // machine that has no decoder at all, and a disabled button beside a sentence about
  // something nobody here can fix is clutter rather than honesty. The distinction is that
  // `refused` is a machine that COULD hear and has been tampered with, which is a fact he
  // should be told rather than a capability that quietly never existed.
  const refused = voiceState === "refused";
  talkToggleBtn.hidden = !(voiceAvailable || voiceModelOffer || refused);
  talkToggleBtn.disabled = refused;
  if (refused) {
    // aria-disabled beside the property so the name is still announced. A `disabled` button
    // is skipped by some screen-reader navigation modes, and a control he can be told about
    // is better than one he cannot reach at all.
    talkToggleBtn.setAttribute("aria-disabled", "true");
  } else {
    talkToggleBtn.removeAttribute("aria-disabled");
  }
  setTalkPressed(voiceMode);
  // The empty box's placeholder points at this button, so it follows whether there is one.
  syncComposerShell(false);
  const note = (r && typeof r.reason === "string") ? r.reason : "";
  voiceUnavailableEl.textContent = refused ? note : "";
  voiceUnavailableEl.hidden = !(refused && note);
  // Round 70: RichScribe is shown as working only once speech can be turned into words, and the
  // tools note that waited for that comes now.
  if (window.RichSuiteTools) window.RichSuiteTools.setVoiceReady(voiceAvailable);
  if (voiceAvailable) {
    const pending = toolsNoteWaitsForVoice;
    toolsNoteWaitsForVoice = null;
    if (pending) maybeOfferTools(true, pending);
    else maybeOfferTools(false);
  }
}

/// Which of the four model rows is on screen, if any. Exactly one, or none.
///
/// A SINGLE FUNCTION WITH THE WHOLE TRUTH IN IT, for the reason `renderVoiceState` is written
/// the same way: a panel assembled by four independent `hidden` toggles is a panel that can
/// show "downloading" and "that download failed" at once, and the CEO would be right either
/// way about which one he believed.
function renderVoiceModelState(which) {
  voiceModelOfferEl.hidden = which !== "offer";
  voiceModelProgressEl.hidden = which !== "progress";
  voiceModelFailedEl.hidden = which !== "failed";
  voiceModelInstalledEl.hidden = which !== "installed";
  // The listening row and the model rows are mutually exclusive by construction: the mic is
  // never open while a model is being fetched, so a model row on screen means the audio rows
  // are off.
  if (which) {
    voiceListeningEl.hidden = true;
    voiceNoAudioEl.hidden = true;
    voiceSpeakingEl.hidden = true;
  }
}

/// The offer sentence, built from what the backend measured rather than from a constant.
///
/// THE SIZE IS NOT TYPED ANYWHERE IN THIS FILE. It arrives as `sizeLabel`, formatted in Rust
/// from `model-costs.json`, whose figure a Rust test holds equal to the `model-pins.json` byte
/// count the transfer is actually verified against. A number in a UI string is a number that
/// drifts from the thing it describes.
function voiceOfferSentence(offer) {
  if (!offer) return "";
  const head = "I can hear you once I download my speech model. It's " + offer.sizeLabel +
    " and it's a one-time download.";
  if (offer.enoughRoom === false) {
    // SAID, AND THE BUTTON STAYS. Free space is not a fixed property of the machine — he can
    // change it while this sentence is on screen — and the download re-checks the disk at the
    // moment it is pressed. A control that re-asks a question is a real control; removing it
    // would leave him a state he can fix and nothing to press when he has.
    return head + " Right now this disk has " + provisionFreeLabel(offer) +
      " free and it needs about " + provisionNeedLabel(offer) +
      ". Free up some space, then ask me again.";
  }
  if (offer.alreadyHave > 0) {
    return head + " Part of it is already here, so this picks up where it left off.";
  }
  return head;
}

/// Sizes a person can read. Deliberately the SAME rule as `provision::human` in Rust — 2 decimal
/// places at GB, 1 at MB and kB — so the two surfaces never quote the same file differently.
function provisionHuman(bytes) {
  const n = Number(bytes);
  if (!isFinite(n)) return "an unknown amount";
  if (n >= 1e9) return (n / 1e9).toFixed(2) + " GB";
  if (n >= 1e6) return (n / 1e6).toFixed(1) + " MB";
  if (n >= 1e3) return (n / 1e3).toFixed(1) + " kB";
  return n + " bytes";
}
function provisionFreeLabel(offer) {
  return offer.freeBytes == null ? "an unknown amount" : provisionHuman(offer.freeBytes);
}
function provisionNeedLabel(offer) {
  return provisionHuman(offer.needFreeBytes);
}

/// **THE TALK CONTROL'S STATE, IN ONE PLACE** — the nightly's D8.
///
/// `aria-pressed` alone made VoiceOver announce the primary affordance of a voice-first
/// product as a bare "checkbox": `title` is a tooltip and is not an accessible name, and
/// there was no `aria-label` at all (audit §D8, read off the accessibility tree).
///
/// The name and the pressed state are set together, by this function and nowhere else, for
/// the reason `renderVoiceModelState` gives about the panel's rows: two attributes
/// maintained at three call sites is two attributes that will eventually disagree, and the
/// half that drifts is the half only a screen-reader user hears.
///
/// **The label says what pressing it will DO**, which is the rule for a toggle whose
/// `aria-pressed` already reports what it IS. "Stop talking" is the action; the state is
/// carried by `aria-pressed="true"` beside it, so nothing is said twice.
function setTalkPressed(pressed) {
  const starting = !!voiceOpening && (!pressed || !!voiceStopping);
  const label = starting ? "Starting…" : pressed ? "Stop talking" : "Talk to Rich";
  // Keep a visible wait indicator even when the pointer leaves the tooltip.
  if (starting) {
    talkToggleBtn.setAttribute("aria-busy", "true");
    talkToggleBtn.replaceChildren("…");
  } else if (talkToggleBtn.hasAttribute("aria-busy")) {
    talkToggleBtn.removeAttribute("aria-busy");
    talkToggleBtn.replaceChildren(talkIcon);
  }
  talkToggleBtn.setAttribute("aria-pressed", pressed ? "true" : "false");
  talkToggleBtn.setAttribute("aria-label", label);
  // Round 51's tooltip (`#composer-tip`), never `title`: the system's would sit on top of it.
  talkToggleBtn.dataset.tip = label;
  if (starting) showComposerTip(talkToggleBtn);
  else if (composerTipFor === talkToggleBtn) hideComposerTip();
  // D21: the inline copies of the icon (greeting, voice row) say what the button says.
  document.querySelectorAll("svg.talk-icon-inline").forEach((i) => i.setAttribute("aria-label", pressed ? "Stop talking" : "Talk to Rich"));
  window.RichProfile.syncTalk();
}

function voiceChatRefused() {
  composerBlockedEl.textContent = sendBlockedReason || "I couldn't start that thread just now. Press Talk to Rich to try again.";
  composerBlockedEl.hidden = false;
}

async function enterVoiceMode() {
  if (voiceOpening) return;
  // THE OFFER PATH OPENS NO DEVICE. `start_voice_capture` is not called at all here, so there
  // is no permission dialog, no orange recording indicator and no "listening…" row on a machine
  // that cannot yet transcribe — the same hot-mic invariant the 2026-09-04 fix established,
  // kept rather than relaxed by the feature that makes the machine able to transcribe later.
  if (!voiceAvailable && voiceModelOffer) {
    voiceMode = true;
    setTalkPressed(true);
    showVoicePanel(true);
    voiceModelOfferLabel.textContent = voiceOfferSentence(voiceModelOffer);
    renderVoiceModelState(voiceModelBusy ? "progress" : "offer");
    return;
  }
  if (!activeThreadId && !draftEntityId) {
    if (launchCreating) return voiceChatRefused();
    if (entityChoice && !entityChoice.chosen) return requireCompanyChoice();
    if (launchSendsHeld.length) return startNewThreadFlow();
    openEntityPicker(id => {
      showEntityView(id, "new");
      if (draftEntityId === id) enterVoiceMode();
    }, { keepComposer: true });
    return;
  }
  if (sendBlockedReason) return voiceChatRefused();
  const request = {};
  voiceOpening = request;
  setTalkPressed(voiceMode);
  // Home and rail pages cover the conversation without changing navTicket.
  const left = () => voiceOpening !== request || homeIsUp() || (window.RichNavRail && window.RichNavRail.page !== "chats");
  try {
    // Wait for the previous controller to release the device before opening it again.
    const ticket = navTicket;
    if (voiceStopping && !(await voiceStopping)) return;
    if (left() || ticket !== navTicket) return;
    let threadId = activeThreadId;
    if (draftEntityId) {
      const company = draftEntityId;
      const row = await createComposerChat(company, provisionalTitle(""), draftActivationRevision);
      if (left() || ticket !== navTicket || company !== draftEntityId) return;
      if (!row) return voiceChatRefused();
      threadId = row.id;
      await openThread(threadId, { voiceDraft: company });
    }
    // Verify the destination before giving this session its fixed binding.
    await switchChain;
    const selected = await invokeQuiet("active_context");
    if (left() || activeThreadId !== threadId) return;
    if (sendBlockedReason || selected?.thread_id !== threadId ||
        selected.entity_id !== threadRow(threadId)?.entity_id) return voiceChatRefused();
    request.threadId = threadId;
    const reportStop = window.RichBug?.stopVoice();
    if (reportStop) {
      await reportStop;
      if (left() || activeThreadId !== threadId) return;
    }
    request.capture = Bridge.invoke("start_voice_capture", { owner: "chat", threadId });
    const opened = await request.capture;
    applyVoiceCapture(opened.capture);
    if (voiceOpening !== request) return;
    if (left()) return exitVoiceMode();
  } catch (e) {
    if (voiceOpening !== request) return;
    // The mic did not open. Do NOT show a listening state — that would be a lie about a hot
    // mic. Stay in text and let Rich explain in one calm line.
    richVoiceSays(
      Bridge.isMock || String(e).startsWith("mock:")
        ? "Talking out loud needs the desktop app. Here in the preview, type to me."
        : String(e)
    );
    return;
  } finally {
    if (voiceOpening === request) {
      voiceOpening = null;
      setTalkPressed(voiceMode);
    }
  }
}

/// Round 51: talking, the box itself becomes the listening panel. The text area gives way (what
/// he had typed is kept, and comes back when voice ends), Send goes, and the plus, the status
/// line and Output stay in the row. Talk to Rich does not move (`placeTalk`).
function showVoicePanel(on) {
  if (on && document.activeElement === inputEl) inputEl.blur();
  // NOT `hidden`: the field is collapsed by `#input-shell.is-voice .composer-field` (style.css),
  // which keeps it rendered. Talk to Rich was under the pointer in the field's placeholder when he
  // pressed it, and WebKit cannot take :hover off elements in a `display: none` subtree, so they
  // stayed hovered after the pointer left (contrast.js's parkPointer, 2026-11-01).
  // AND THE BOX KEEPS ITS HEIGHT (his correction: no button jumping when talk is toggled). With
  // several lines typed, the listening panel takes the text area's height, so the row under it,
  // and Talk to Rich in that row, stay where they were.
  voicePanelEl.style.minHeight = on ? inputEl.offsetHeight + "px" : "";
  inputShellEl.classList.toggle("is-voice", on);
  voicePanelEl.hidden = !on;
  syncComposerMode();
}

const missingSpeech = "I missed the end. Nothing was sent. Please finish the message before sending.";

function showVoiceDraftLine() {
  const stopFailed = chatMicOpen() && voiceCapture.stopFailed;
  if (stopFailed || (beforeSpeech.has(draftAuthorshipKey()) && !sendBlockedReason)) {
    composerBlockedEl.textContent = stopFailed ? releaseFailed : missingSpeech;
    composerBlockedEl.hidden = false;
  }
}

function clearVoiceDraftLine() {
  beforeSpeech.delete(draftAuthorshipKey());
  if (composerBlockedEl.textContent === missingSpeech) composerBlockedEl.hidden = true;
}

async function collectVoiceDrafts() {
  const pending = await invokeQuiet("take_voice_drafts");
  if (!Array.isArray(pending)) return;
  for (const { threadId, text } of pending) {
    const here = threadId === draftAuthorshipKey();
    if (!beforeSpeech.has(threadId)) {
      beforeSpeech.set(threadId, {
        text: here ? inputEl.value : drafts.get(threadId) || "",
        saved: authoredDrafts.get(threadId),
      });
    }
    if (text) restoreUnsentText(text, threadId, null, true);
    if (here) showVoiceDraftLine();
  }
}

// The event only wakes the reader. A window that was closed takes
// everything still waiting at startup, in recognition order.
let voiceCollection = Promise.resolve();
function refreshVoiceDrafts() {
  voiceCollection = voiceCollection.then(collectVoiceDrafts, collectVoiceDrafts);
  return voiceCollection;
}
Bridge.listen("rich://voice-drafts", refreshVoiceDrafts).then(refreshVoiceDrafts);

const releaseFailed = "The microphone is still on. Press Stop talking again.";

function chatMicOpen() {
  return voiceCapture.open && voiceCapture.owner === "chat";
}

function voiceInThisChat() {
  return chatMicOpen() && voiceCapture.threadId === activeThreadId && !voiceStopping;
}

function showCapture(open) {
  voiceMode = open;
  voiceBusy = false;
  setTalkPressed(open);
  showVoicePanel(open);
  if (open) {
    renderVoiceModelState(null);
    renderVoiceState("listening", false);
    renderVoiceLevel(0);
  }
}

function applyVoiceCapture(fact) {
  if (!fact || !(fact.revision > voiceCapture.revision)) return;
  if (fact.open && fact.owner !== "chat" && fact.owner !== "report") return;
  const wasChat = chatMicOpen();
  voiceCapture = fact;
  // A speech model offer is a panel without a stream.
  if (chatMicOpen() || wasChat) showCapture(chatMicOpen());
  if (fact.owner === "report") window.RichBug?.captureChanged(fact);
  if (composerBlockedEl.textContent === releaseFailed) composerBlockedEl.hidden = true;
  showVoiceDraftLine();
}

// Subscribe first so a release during startup cannot be missed. A late
// snapshot can never undo a newer event.
Bridge.listen("rich://voice-capture", ({ payload }) => applyVoiceCapture(payload))
  .then(() => invokeQuiet("voice_capture_state")).then(applyVoiceCapture);

async function exitVoiceMode() {
  const opening = voiceOpening;
  voiceOpening = null;
  if (voiceStopping) {
    setTalkPressed(voiceMode);
    return voiceStopping;
  }
  if (!chatMicOpen() && !opening?.capture) {
    showCapture(false);
    return true;
  }
  const threadId = opening?.threadId ?? voiceCapture.threadId;
  const stop = async () => {
    if (opening?.capture) await opening.capture.catch(() => {});
    try {
      const revision = chatMicOpen() ? voiceCapture.revision : null;
      applyVoiceCapture(await Bridge.invoke("stop_voice_capture", { owner: "chat", threadId, revision }));
      return !chatMicOpen();
    } catch {
      applyVoiceCapture(await invokeQuiet("voice_capture_state"));
      if (chatMicOpen()) {
        composerBlockedEl.textContent = releaseFailed;
        composerBlockedEl.hidden = false;
      }
      return !chatMicOpen();
    }
  };
  const closing = voiceStopping = stop();
  const closed = await closing;
  if (voiceStopping === closing) voiceStopping = null;
  if (closed && !voiceOpening && activeThreadId === threadId) inputEl.focus();
  return closed;
}

talkToggleBtn.addEventListener("click", () => {
  if (voiceOpening || (voiceMode && !voiceStopping)) exitVoiceMode();
  else enterVoiceMode();
});

bargeInBtn.addEventListener("click", () => {
  // The instant override while AEC is interim (the UX direction §4.1). The panel is NOT flipped here —
  // rich://voice-state reports what actually happened to the audio.
  Bridge.invoke("voice_barge_in").catch(() => {});
});

/// The no-audio row's CONTROL. `#voice-state-no-audio` says "check your mic isn't muted",
/// which is a state the CEO can change — and until this handler existed the app then gave
/// him nothing to press once he had changed it. A state the user could change that renders
/// without the control that changes it is not a status, it is a request.
///
/// Re-opening capture is the only recovery this app can actually perform (a muted mic, or a
/// device another app grabbed and released, are both fixed by a fresh `start_voice_capture`),
/// or it listens to another connected input when he presses that one's name (`input`). Nothing here
/// claims to unmute anything.
///
/// THE HOT-MIC INVARIANT IS PRESERVED. `renderVoiceState("listening", false)` runs only
/// AFTER `start_voice_capture` resolves, exactly as `enterVoiceMode` does it; if the mic
/// still refuses to open, voice mode is torn down rather than left showing a listening dot
/// over a dead device.
async function retryVoice(input) {
  if (voiceRetryBtn.disabled) return;
  voiceRetryBtn.disabled = true;
  const threadId = activeThreadId, ticket = navTicket;
  try {
    if (input) {
      try { await Bridge.invoke("choose_voice_input", { input }); }
      catch (e) { return richVoiceSays(String(e)); }
    }
    if (await exitVoiceMode() && threadId && activeThreadId === threadId && ticket === navTicket && !voiceOpening) {
      await enterVoiceMode();
    }
  } finally {
    voiceRetryBtn.disabled = false;
  }
}
voiceRetryBtn.addEventListener("click", () => retryVoice());

// ---------------------------------------------------------------------------------------
// GETTING THE SPEECH MODEL. Four controls and one event.
// ---------------------------------------------------------------------------------------

/// Start the download. The ONLY thing that starts one — there is no timer, no launch hook and
/// no retry loop anywhere in this file, because half a gigabyte off somebody's connection is
/// not a thing an app decides on its own.
async function startModelDownload() {
  if (voiceModelBusy) return;
  voiceModelBusy = true;
  voiceModelProgressLabel.textContent = "Getting my speech model ready…";
  voiceModelBar.style.width = "0%";
  renderVoiceModelState("progress");
  try {
    await Bridge.invoke("provision_speech_model");
    // THE OUTCOME IS NOT READ FROM HERE. `rich://voice-model` reports it, and it reports the
    // same thing to a window that reloaded mid-download — so taking the verdict from this
    // resolved promise would be a second source of truth that is right slightly more often.
  } catch (e) {
    // The command rejected before any event could be emitted (no decoder, no pin, nowhere to
    // put it). Rich's own sentence comes back as the rejection.
    voiceModelBusy = false;
    voiceModelFailedLabel.textContent = Bridge.isMock || String(e).startsWith("mock:")
      ? "Downloading my speech model needs the desktop app. Here in the preview, type to me."
      : String(e);
    voiceModelRetryBtn.hidden = true;
    renderVoiceModelState("failed");
  }
}

voiceModelGetBtn.addEventListener("click", startModelDownload);
voiceModelRetryBtn.addEventListener("click", startModelDownload);

voiceModelStopBtn.addEventListener("click", () => {
  // The button goes quiet immediately so a second press cannot queue a second stop, and the
  // ROW does not change until the backend says it stopped. A panel that flips to "stopped" on
  // the press is claiming an outcome it has not been told.
  voiceModelStopBtn.disabled = true;
  Bridge.invoke("cancel_speech_model_download").catch(() => {});
});

voiceModelListenBtn.addEventListener("click", async () => {
  // He has a model now. This is the first moment the microphone may open, and it opens because
  // he pressed a button whose label says so.
  renderVoiceModelState(null);
  const ticket = navTicket;
  await exitVoiceMode();
  await refreshVoiceReadiness();
  if (voiceAvailable && navTicket === ticket) await enterVoiceMode();
});

/// Progress, verification and outcome of a model download.
///
/// **RENDERED WHETHER OR NOT VOICE MODE IS OPEN**, unlike `rich://voice-state`. A download the
/// CEO started and then tabbed away from is still running, and a window that dropped its events
/// because a panel was closed would show him a stale offer for a model that finished installing
/// four minutes ago.
Bridge.listen("rich://voice-model", ({ payload }) => {
  const phase = payload && payload.phase;
  if (phase === "started" || phase === "progress") {
    voiceModelBusy = true;
    const total = Number(payload.total) || 0;
    const got = Number(payload.received) || 0;
    const pct = total > 0 ? Math.min(100, Math.round((got / total) * 100)) : 0;
    voiceModelBar.style.width = pct + "%";
    voiceModelProgressLabel.textContent =
      "Downloading my speech model: " + pct + "% of " + payload.totalLabel + ".";
    voiceModelStopBtn.disabled = false;
    if (voiceMode) renderVoiceModelState("progress");
    return;
  }
  if (phase === "verifying") {
    voiceModelBusy = true;
    voiceModelBar.style.width = "100%";
    // ITS OWN SENTENCE, because it is its own wait. Hashing this file takes about a second, and
    // a bar frozen at 100% with the download's words still under it is where somebody decides
    // the app has hung.
    voiceModelProgressLabel.textContent = "Checking my speech model is the one I expected…";
    voiceModelStopBtn.disabled = true;
    if (voiceMode) renderVoiceModelState("progress");
    return;
  }
  if (phase === "installed") {
    voiceModelBusy = false;
    // The answer to "can this machine hear" has changed, so it is asked again. This is the
    // round trip the old "one read, at launch" comment said could never matter.
    refreshVoiceReadiness();
    if (voiceMode) renderVoiceModelState("installed");
    return;
  }
  if (phase === "failed") {
    voiceModelBusy = false;
    voiceModelFailedLabel.textContent = payload.message ||
      "I couldn't set up my hearing just now. Ask me again in a moment.";
    // THE BACKEND DECIDES WHETHER ASKING AGAIN COULD HELP, not this file, and the field is
    // `askAgain` rather than `retryable` because those are two different questions —
    // `Finding::worth_asking_again` in provision.rs states the difference and the defect that
    // separating them removed. A sentence that ends "Sign in to the network, then ask me again"
    // needs this button; the automatic attempt loop, which would just fetch the same login page,
    // does not run for it. A UI inferring either from the wording would guess wrong the first
    // time the wording improved.
    voiceModelRetryBtn.hidden = payload.askAgain !== true;
    voiceModelStopBtn.disabled = false;
    if (voiceMode) renderVoiceModelState("failed");
  }
});

Bridge.listen("rich://voice-state", ({ payload }) => {
  if (!chatMicOpen() || payload.owner === "report" || payload.state === "off" ||
      (payload.threadId && payload.threadId !== activeThreadId)) return;
  if (payload.noAudio) renderVoiceInputs(payload.input, payload.otherInputs);
  renderVoiceState(payload.state, payload.noAudio);
  renderVoiceLevel(payload.level);
});

Bridge.listen("rich://voice-transcript", ({ payload }) => {
  if (payload.owner === "report" || !voiceInThisChat() ||
      (payload.threadId && payload.threadId !== activeThreadId)) return;
  // What the CEO said appears in the thread the moment it is recognized — voice and text are
  // one conversation, so this is an ordinary user turn, not a call artefact. The reconciled
  // ledger snapshot replaces it when the turn completes.
  // The same optimistic path a typed send takes: a synthetic id, re-keyed onto the real
  // turn the moment `rich://turn-status` names one. Voice and text are one conversation.
  window.RichTimeline.addPendingUserMessage(timelineModel, payload.text, payload.at || Date.now());
  followBottom = true;
  scheduleRender();
});

/// **VOICE STOPPED — and if the setting up is why, the offer comes back with the sentence.**
///
/// The backend's spoken arm now refuses a turn on a stale or missing engine with
/// `setup_view::SETUP_INCOMPLETE_*`, whose own words are *"I've put the setting up back on
/// your screen: press Set it up"*. This line is what makes that true rather than a claim —
/// exactly as `send()` does it for the typed path, one layer down.
///
/// **THE DISK IS ASKED; THE SENTENCE IS NEVER MATCHED.** Reading the refusal's text to decide
/// what it meant would be a second copy of a decision the backend already made, and the two
/// would drift the first time a word changed. `setup_status` is the same question `init()`
/// asks at boot, so there is one answer and one place it comes from.
///
/// **AND THE REOPEN IS NOT GATED ON `voiceMode`**, unlike the sentence above it. The panel can
/// close between an utterance being submitted and its refusal arriving; a promise that the
/// offer is back on screen must not depend on that race. The cost is one `setup_status` call
/// on an error path, and only on an error path.
Bridge.listen("rich://voice-error", async ({ payload }) => {
  if (payload.owner === "report") return;
  if (voiceMode && (!payload.threadId || payload.threadId === activeThreadId)) richVoiceSays(payload.message);
  const setupNow = await refreshSetup();
  if (setupNow && setupNow.ask && setupNow.ask.items.length) maybeAskAboutSetup();
});

/// Voice is WORKING, and something about how it is working is worth him knowing — today, that
/// this machine could not carry the more accurate recognizer (`hardware.rs`). Sent once, at
/// voice-mode start, and only when the product has quietly made a choice on his behalf.
///
/// SAME RENDER PATH AS voice-error, DIFFERENT CHANNEL, and the difference is not cosmetic: the
/// handler above is for voice STOPPING, and a degradation is not that. It introduces no new
/// style — `richVoiceSays` adds a local notice, which renders as one of Rich's own messages
/// (`.tl-prose`, `var(--ink)` on `var(--ground)`: 14.55:1 in dark and 14.90:1 in light, both
/// computed, both far above the 4.5:1 floor).
///
/// NOT SUPPRESSED WHEN THE PANEL IS CLOSED, unlike its neighbors. The other three handlers bail
/// on `!voiceMode` because they drive the live panel and a stale one is worse than none. This one
/// is a sentence in the thread explaining a decision that has already been made and will hold for
/// the whole session — dropping it because a panel closed would lose the one thing this work
/// exists to say out loud.
Bridge.listen("rich://voice-notice", ({ payload }) => {
  if (!payload?.message || payload.owner === "report" || (payload.threadId && payload.threadId !== activeThreadId)) return;
  richVoiceSays(payload.message);
});

/// **A background result, pushed** (background-work spec §3.4/§3.8).
///
/// Held rather than said if a turn is running or voice mode is mid-sentence — §3.5's
/// "never mid-sentence", and §0 row 6's "the next time you are listening".
///
/// **Not suppressed when the drill-down is closed, and not gated on the work poll**, which
/// is the whole reason this event exists: that poll is gated on
/// `mainView === "conversation" && !document.hidden`, so it cannot carry a result that
/// lands while he is elsewhere.
Bridge.listen("rich://work-notice", ({ payload }) => {
  if (!payload || !payload.notice || !payload.notice.text) return;
  if (payload.threadId !== activeThreadId) return;
  drainWorkNotices();
});

// Relay the reply stream to the speaker. Separate listeners so the render path above is
// untouched; each is a no-op unless voice mode is on.
// A reply that begins during a recording stays silent even if it finishes after hang-up.
const silentMeetingReplies = new Set();
function voiceReply(payload) {
  if (!payload?.threadId || !payload?.turnId) return null;
  return { threadId: payload.threadId, turnId: payload.turnId };
}
Bridge.listen("rich://turn-started", ({ payload }) => {
  if (window.RichMeetingNotes?.recording?.()) silentMeetingReplies.add(payload.turnId);
  if (voiceInThisChat() && payload.threadId === activeThreadId) Bridge.invoke("voice_turn_started", { reply: voiceReply(payload) }).catch(() => {});
});
Bridge.listen("rich://chunk", ({ payload }) => {
  if (voiceInThisChat() && payload.threadId === activeThreadId && !silentMeetingReplies.has(payload.turnId)) Bridge.invoke("voice_speak_delta", { text: payload.textDelta, reply: voiceReply(payload) }).catch(() => {});
});
Bridge.listen("rich://turn-completed", ({ payload }) => {
  silentMeetingReplies.delete(payload.turnId);
  if (!voiceInThisChat() || payload.threadId !== activeThreadId) return;
  Bridge.invoke("voice_speak_end", { reply: voiceReply(payload) }).catch(() => {});
  Bridge.invoke("voice_turn_ended").catch(() => {});
});
// A TURN THAT DIED SAYS SO OUT LOUD (open-items row 3.30, answer 1).
//
// WAS: `voice_speak_end` + `voice_turn_ended`, the same pair `turn-completed` uses above.
// `speak_end` FLUSHES the sentence chunker's tail, and on a turn that died mid-sentence the
// tail is half a sentence that will never be completed — so Rich spoke half a sentence,
// trailed off, and said nothing else. In voice mode the CEO is listening rather than
// reading, and trailing off is exactly what a person does while thinking, so he waits for
// the rest of an answer that is not coming. That is the row's own words: "the CEO is
// speaking to a system that has stopped listening and does not know it."
//
// `voice_turn_cut_off` drops the fragment, SPEAKS the cut-off notice, and ends the turn —
// all three, in that order (`richos_voice::controller::CutOffDesk`). It replaces BOTH calls
// rather than joining them: `turn_ended` is inside it, because a caller who could forget the
// second half is a caller who will.
//
// `payload.reason` is relayed as it stands. For an upstream failure it is the sentence
// `richos-core`'s `upstream.rs` authored; for anything else it is whatever the backend said.
// Nothing here parses it — one classifier owns that decision and it is not this file.
Bridge.listen("rich://turn-error", ({ payload }) => {
  const silent = silentMeetingReplies.delete(payload?.turnId);
  if (!voiceInThisChat() || payload.threadId !== activeThreadId) return;
  if (silent) {
    Bridge.invoke("voice_turn_ended").catch(() => {});
    return;
  }
  Bridge.invoke("voice_turn_cut_off", { reason: (payload && payload.reason) || null, reply: voiceReply(payload) }).catch(() => {});
});

// ---------------------------------------------------------------------------------------
// Assertiveness dial (§5.2) — one plain 3-way preference, default Quiet. Backed by the
// real `get_assertiveness`/`set_assertiveness` commands (main.rs -> richos-core's
// config.rs — durable, survives restart, default Quiet). `localStorage` stays as an
// INSTANT local cache only (so the popover paints correctly before the async backend
// round-trip resolves, and so the mock harness — which doesn't wire these commands —
// still behaves exactly as before): every write goes to both; the backend is the
// source of truth and wins on the next launch's `syncAssertivenessFromBackend()`.
// ---------------------------------------------------------------------------------------
const ASSERTIVENESS_KEY = "richos.assertiveness";
function getAssertiveness() {
  return window.localStorage.getItem(ASSERTIVENESS_KEY) || "quiet";
}
function setAssertiveness(v) {
  window.localStorage.setItem(ASSERTIVENESS_KEY, v);
  Bridge.invoke("set_assertiveness", { level: v }).catch(() => {
    // Unwired (mock harness) or a genuine write failure — the local cache already
    // reflects the CEO's choice for this session; nothing to show the CEO for this.
  });
}
function checkAssertivenessRadio(value) {
  for (const input of document.querySelectorAll('input[name="assertiveness"]')) {
    input.checked = input.value === value;
  }
}
(function initAssertivenessControl() {
  checkAssertivenessRadio(getAssertiveness());
  for (const input of document.querySelectorAll('input[name="assertiveness"]')) {
    input.addEventListener("change", () => setAssertiveness(input.value));
  }
})();
async function syncAssertivenessFromBackend() {
  try {
    const backendValue = await Bridge.invoke("get_assertiveness");
    window.localStorage.setItem(ASSERTIVENESS_KEY, backendValue);
    checkAssertivenessRadio(backendValue);
  } catch (_e) {
    // Unwired (mock harness): the localStorage-only value already painted correctly.
  }
}
// ---------------------------------------------------------------------------------------
// RICH'S MODEL (CEO §119; round 23). Two rows: "talks with you" (the conversation, Rich) and
// "directs your team" (the team's back end, Stu in the record, never named in the app, §110),
// each Opus or Fable (Fable the default since round 86), each with its own effort (round 86, below). Backed by `get_lease_models` /
// `set_lease_models` (main.rs -> richos-core's config.rs).
//
// HELD WHILE PREFERENCES IS OPEN, SAVED AND APPLIED WHEN IT CLOSES. The CEO's addendum, his
// words: "No, there's no need for any confirm step. The switch simply shouldn't happen while
// the user is still on that preferences screen. Closing the preferences panel IS the
// confirmation that the settings chosen there now need to be saved and implemented." So a
// click on a row changes `modelDraft` and what the popover shows, and nothing else: no
// command, no write, no toast. `commitModelChoice()` runs on every close (the gear, Escape, a
// click outside) and is the one place the choice leaves this file. The leases take it at their
// next boundary — his next reply, the team's next job (`spine.rs`'s `MODEL_CHANGED`,
// `work_host.rs`'s `renew_if_model_changed`) — because a lease is never swapped mid-turn.
// ---------------------------------------------------------------------------------------
// ROUND 86: THE EFFORT LEVEL (CEO 2026-11-17: "do the mockups for the effort level. For both.").
// Until this round the effort was fixed in code by role (in `native.rs`: the
// conversation at low, the work at high, on either model) and shown nowhere but the words
// "Opus · high effort". Now each row carries a five-step effort control under its model, the
// five levels Claude Code accepts. EACH MODEL KEEPS ITS OWN EFFORT, per row: the control
// shown is the effort of the model chosen above it, so Opus and Fable can run at different
// levels, and switching the model brings that model's level back.
//
// THE DEFAULTS (CEO 2026-11-17, decided: "Yeah, let's set those as default in the mockups now
// and then implement those defaults as well."): Rich on Fable at low effort when he talks with
// you, and on Fable at medium effort when he directs your team. Opus keeps today's levels as its
// own (low and high), so choosing Opus in a row runs it exactly as the app does today. Until this
// round both rows defaulted to Opus, low and high. CEO 2026-11-26: "for Rich let's change our
// recommendation (and default setting) to "High" when the user selects Opus instead of Fable for
// Rich." So Opus is at high in both rows now (`EffortLevel::recommended` in config.rs holds the
// same four levels, for a level nobody chose). The levels are stored per row and per model
// (`config.rs`'s `EffortLevel`), each lease is started with its row's level (`--effort`), and a
// level saved while a session runs is sent to it (`set_lease_models` in src-tauri).
// Held while Settings is open and saved on close, exactly like the model.
const MODEL_ROWS = [
  ["rich", "md-rich", "md-rich-state", "ef-rich"],
  ["stu", "md-stu", "md-stu-state", "ef-stu"],
];
const MODEL_NAME = { opus: "Opus", fable: "Fable" };
const EFFORT_LEVELS = ["low", "medium", "high", "xhigh", "max"];
const EFFORT_NAME = { low: "Low", medium: "Medium", high: "High", xhigh: "Extra high", max: "Max" };
const MODEL_DEFAULT = { rich: "fable", stu: "fable" };
const EFFORT_DEFAULT = {
  rich: { opus: "high", fable: "low" },
  stu: { opus: "high", fable: "medium" },
};
// What each level means, in the row's own terms: replies for the conversation, work for the team.
const EFFORT_SAY = {
  rich: {
    low: "His fastest replies. He thinks briefly before each one.",
    medium: "Quick replies, with a little more thought behind them.",
    high: "He thinks each reply through, so replies take longer.",
    xhigh: "He thinks hard before every reply. Expect noticeable waits.",
    // ROUND 86.1: Max no longer promises his deepest thinking (CEO 2026-11-17: "it has a strong
    // tendency to yield less than great results and does that at an extremely high cost").
    max: "The slowest replies, at an extremely high cost and often less than great results.",
  },
  stu: {
    low: "Work gets done fastest, with the least checking.",
    medium: "Faster work, with some checking as he goes.",
    high: "Careful work, checked as he goes.",
    xhigh: "Extra care on hard work. Jobs take longer.",
    max: "The slowest jobs, at an extremely high cost and often less than great results.",
  },
};
// ROUND 86.1: THE DEFAULTS ARE THE RECOMMENDED LEVELS, AND MAX IS WARNED AGAINST (CEO 2026-11-17:
// "We need some way to communicate that the default effort levels that we have there are the
// recommended effort levels for nearly all kinds of work. And that increasing those effort levels
// is generally NOT recommended."). Each model's default level is named "recommended" (in the
// heading, and by a marker under its step); a level above it says "Generally not recommended."
// before what it means; Max says "Not recommended for anything." and choosing it opens a warning.
const EFFORT_ABOVE = "Generally not recommended.";
const EFFORT_MAX = "Not recommended for anything.";
const ROW_DOES = { rich: "talks with you", stu: "directs your team" };
const EFFORT_COST = "Fable and higher effort both use up your Claude limits faster. Each model keeps its own effort.";
const EFFORT_TAIL = "Fable is more capable than Opus. " + EFFORT_COST;

function effortCopy(e) {
  const out = {};
  for (const who of ["rich", "stu"]) {
    out[who] = {};
    for (const m of ["opus", "fable"]) {
      const v = e && e[who] && e[who][m];
      out[who][m] = EFFORT_LEVELS.includes(v) ? v : EFFORT_DEFAULT[who][m];
    }
  }
  return out;
}
function choiceCopy(c) {
  return { rich: c.rich, stu: c.stu, effort: effortCopy(c.effort) };
}
function effortWords(level) {
  return EFFORT_NAME[level].toLowerCase() + " effort";
}
function rowIsDefault(c, who) {
  const m = MODEL_DEFAULT[who];
  return c[who] === m && c.effort[who][m] === EFFORT_DEFAULT[who][m];
}
/// What is saved, as the store last said. The default until the first read answers.
let modelSaved = { rich: MODEL_DEFAULT.rich, stu: MODEL_DEFAULT.stu, effort: effortCopy(null) };
/// What Settings shows while it is open. Equal to `modelSaved` whenever it is closed.
let modelDraft = choiceCopy(modelSaved);
/// THE SETTINGS HE PRESSED WHILE SETTINGS WAS OPEN, by the file's key (`rich_model`,
/// `stu_effort_fable`): sent with the save as `chosen`. A value pressed and left as it was, or
/// changed and set back before Settings closed, is his choice of that value, and the file
/// records it as one (CEO 2026-11-17: "make sure that from now on, the settings can always tell
/// what is what"). Without this, only a value that ended up different was ever saved. The
/// pointer over a step is a preview, not a press.
let modelPressed = new Set();
/// A step the pointer is over, per row, shown as a preview until it is pressed.
const effortPreview = { rich: null, stu: null };
function modelValue(v, who) {
  return v === "fable" || v === "opus" ? v : MODEL_DEFAULT[who];
}

/// A level's name as the row's head shows it. ROUND 86.1: the default level is the recommended
/// one; "recommended" alone on the row's default model, and on the other model it says whose.
function effortName(who, model, level) {
  const def = EFFORT_DEFAULT[who][model];
  const defWord = model === MODEL_DEFAULT[who] ? " · recommended" : ` · recommended for ${MODEL_NAME[model]}`;
  return EFFORT_NAME[level] + (level === def ? defWord : level === "max" ? " · not recommended" : "");
}
function paintEffort(who, efId, rising) {
  const ef = el(efId);
  if (!ef) return;
  const model = modelDraft[who];
  const level = modelDraft.effort[who][model];
  const idx = EFFORT_LEVELS.indexOf(level);
  const def = EFFORT_DEFAULT[who][model];
  const peek = effortPreview[who];
  const shown = peek || level;
  ef.dataset.level = String(idx + 1);
  ef.dataset.model = model;
  ef.classList.toggle("is-rising", !!rising);
  ef.classList.toggle("is-peek", !!peek && peek !== level);
  const modelEl = ef.querySelector(".ef-model");
  if (modelEl.textContent !== MODEL_NAME[model]) {
    modelEl.textContent = MODEL_NAME[model];
    modelEl.classList.remove("is-new");
    void modelEl.offsetWidth;
    modelEl.classList.add("is-new");
  }
  const defIdx = EFFORT_LEVELS.indexOf(def);
  const shownIdx = EFFORT_LEVELS.indexOf(shown);
  ef.dataset.def = String(defIdx);
  ef.dataset.shown = shownIdx > defIdx ? (shown === "max" ? "max" : "above") : shown === def ? "rec" : "below";
  ef.querySelector(".ef-name").textContent = effortName(who, model, shown);
  // NO JITTER (CEO 2026-11-26, his recording: "a weird jittering issue when moving the mouse above
  // "Recommended""). The name sits in a box as wide as the widest name this row can show on this
  // model (each level's name, held unseen in `.ef-size`, style.css), so the pointer's preview never
  // moves the name to or from a line of its own under "Effort on Opus". It used to: in his window
  // "Low · recommended for Opus" had its own line, the pointer just under the steps previewed a
  // level with a short name that fits beside the label, the head lost that line, the steps jumped
  // up out from under the pointer, the preview ended, the line came back, and so on.
  ef.querySelectorAll(".ef-size").forEach((size, i) => {
    const text = effortName(who, model, EFFORT_LEVELS[i]);
    if (size.textContent !== text) size.textContent = text;
  });
  const say = ef.querySelector(".ef-say");
  say.textContent = "";
  if (shownIdx > defIdx) {
    const warn = document.createElement("strong");
    warn.className = "ef-caution";
    warn.textContent = shown === "max" ? EFFORT_MAX : EFFORT_ABOVE;
    say.append(warn, " ");
  }
  say.append(EFFORT_SAY[who][shown]);
  const peekIdx = peek ? EFFORT_LEVELS.indexOf(peek) : -1;
  ef.querySelectorAll(".ef-step").forEach((step, i) => {
    const on = i === idx;
    step.setAttribute("aria-checked", String(on));
    step.tabIndex = on ? 0 : -1;
    step.classList.toggle("is-filled", i <= idx);
    step.classList.toggle("is-top", on);
    step.classList.toggle("is-default", EFFORT_LEVELS[i] === def);
    step.classList.toggle("is-peek", peekIdx >= 0 && i <= peekIdx && i > idx);
    step.classList.toggle("is-drop", peekIdx >= 0 && i > peekIdx && i <= idx);
  });
}
function paintModelRows(lit, rising) {
  for (const [who, segId, stateId, efId] of MODEL_ROWS) {
    const seg = el(segId);
    if (!seg) continue;
    const v = modelDraft[who];
    seg.dataset.v = v;
    for (const opt of seg.querySelectorAll(".seg-opt")) {
      const on = opt.dataset.v === v;
      opt.setAttribute("aria-checked", String(on));
      opt.tabIndex = on ? 0 : -1;
    }
    el(stateId).textContent = rowIsDefault(modelDraft, who) ? "default" : "";
    if (lit === who && v === "fable") {
      seg.classList.remove("is-lit");
      void seg.offsetWidth;
      seg.classList.add("is-lit");
    }
    paintEffort(who, efId, rising === who);
  }
  const note = el("md-note");
  if (note) {
    const moved = ["rich", "stu"].filter((who) => !rowIsDefault(modelDraft, who));
    if (moved.length === 0) {
      const both = MODEL_DEFAULT.rich === MODEL_DEFAULT.stu ? `${MODEL_NAME[MODEL_DEFAULT.rich]} is the default for both. ` : "";
      note.textContent = both + (MODEL_DEFAULT.rich === "fable" ? EFFORT_COST : EFFORT_TAIL);
    } else {
      const lead = moved
        .map((who) => {
          const lvl = modelDraft.effort[who][modelDraft[who]];
          return `Rich ${ROW_DOES[who]} on ${MODEL_NAME[modelDraft[who]]} at ${effortWords(lvl)}${lvl === "max" ? ", which is not recommended" : ""}.`; // ROUND 86.1
        })
        .join(" ");
      const team = modelDraft.stu === "fable" ? " Your teammates keep their own models." : "";
      note.innerHTML = `<strong>${lead}</strong> ${EFFORT_COST}${team}`;
    }
    note.classList.toggle("is-fable", moved.length > 0);
  }
}
/// What Settings shows after a press is HELD by the app, neither saved nor applied, so that
/// closing the window or quitting with Settings still open saves it too (`hold_lease_models`
/// in src-tauri). Closing Settings saves it as before, and nothing is held after that.
///
/// A MAX NOBODY CONFIRMED IS NEVER HELD. Max shows in the row the moment it is pressed, with its
/// warning over it; until "Use Max anyway" is pressed, what is held for that row is the level
/// that is saved, so a window closed on the open warning cannot save Max. A confirmation lasts
/// only while the row stays on Max: lowered and chosen again, Max waits for its new warning.
const maxKept = new Set();
// The level a row left for a Max chosen in this Settings visit, until its warning is answered.
// A saved Max lowered and then chosen again is a new Max like any other: until "Use Max anyway"
// is pressed, what is held is the level it was chosen from, never the saved Max (review
// rv-20261126T112554Z-6b571438-ca3d, finding 3).
const maxFrom = new Map();
function holdModelDraft() {
  const held = choiceCopy(modelDraft);
  for (const who of ["rich", "stu"]) {
    for (const m of ["opus", "fable"]) {
      const row = `${who}_${m}`;
      if (held.effort[who][m] !== "max" || maxKept.has(row)) continue;
      if (modelSaved.effort[who][m] !== "max") {
        held.effort[who][m] = modelSaved.effort[who][m];
      } else if (maxFrom.has(row)) {
        held.effort[who][m] = maxFrom.get(row);
      }
    }
  }
  Bridge.invoke("hold_lease_models", { rich: held.rich, stu: held.stu, effort: held.effort, chosen: [...modelPressed].sort() })
    .catch(() => {});
}
function pickModel(who, v, focus) {
  modelPressed.add(`${who}_model`);
  if (modelDraft[who] === v) {
    holdModelDraft();
    return;
  }
  modelDraft[who] = v;
  effortPreview[who] = null;
  holdModelDraft();
  paintModelRows(who);
  if (focus) el(who === "rich" ? "md-rich" : "md-stu").querySelector(`[data-v="${v}"]`).focus();
}
function pickEffort(who, level, focus) {
  const model = modelDraft[who];
  const before = modelDraft.effort[who][model];
  modelPressed.add(`${who}_effort_${model}`);
  effortPreview[who] = null;
  if (before === level) {
    holdModelDraft();
    paintModelRows(null);
    return;
  }
  modelDraft.effort[who][model] = level;
  // A confirmation covers the Max it was given for: once the row leaves Max, a Max chosen again
  // has its own warning to answer before it is held.
  maxKept.delete(`${who}_${model}`);
  if (level === "max") maxFrom.set(`${who}_${model}`, before);
  else maxFrom.delete(`${who}_${model}`);
  holdModelDraft();
  const rising = EFFORT_LEVELS.indexOf(level) > EFFORT_LEVELS.indexOf(before);
  paintModelRows(null, rising ? who : null);
  const ef = el(who === "rich" ? "ef-rich" : "ef-stu");
  // ROUND 86.1: reaching Max no longer runs a pass of light across the steps (round 86 did): it
  // is not a reward. The Max bar turns the warning color instead (style.css) and the warning opens.
  if (focus) ef.querySelector(`.ef-step[data-l="${level}"]`).focus();
}

// ROUND 86.1: THE MAX WARNING (CEO 2026-11-17: "If the user selects the Max effort, show a warning
// discouraging the user from picking that effort level because the Max effort level should never be
// used for anything. So, maybe a popup with something like: 'WARNING! The Max effort level is NOT
// recommended for anything. Because it has a strong tendency to yield less than great results and
// does that at an extremely high cost!'"). It opens every time Max is newly chosen, by a press, at
// the end of a drag, or from the keyboard. Its first button, which has the focus, goes back to that
// model's recommended level; the second keeps Max. Escape and a press outside the card are the
// first button, the safe one. It lives inside the Settings wrapper, so a press on it never closes
// Settings, and nothing is saved until Settings closes, as with every choice there.
// THE APP, NOT THE ROUND: the round's card claimed `aria-modal`. In the app's WebKit that leaves
// Settings out of the accessibility tree while the focus is in the card (appearance.js check
// 7c, which refuses it for every overlay), so it is an alertdialog without it; the Tab
// handler below is what keeps the focus on its two buttons. And the role is on the wrapper,
// which holds the veil as well as the card: the veil over the page is then the dialog's own, as
// the app's other dialogs have it, which is what tells the contrast walk (and anything else
// reading the roles) that the page under it is not being read while the warning is up.
let maxWarn = null;
function maxWarnDialog() {
  if (maxWarn) return maxWarn;
  const host = document.getElementById("settings") || document.body;
  const wrap = document.createElement("div");
  wrap.className = "efw";
  wrap.setAttribute("role", "alertdialog");
  wrap.setAttribute("aria-labelledby", "efw-title");
  wrap.setAttribute("aria-describedby", "efw-body");
  wrap.hidden = true;
  wrap.innerHTML = `
    <div class="efw-scrim"></div>
    <div class="efw-card">
      <div class="efw-top">
        <span class="efw-icon" aria-hidden="true"><svg viewBox="0 0 24 24" width="26" height="26"><path d="M12 3.2 1.9 20.6h20.2L12 3.2Z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M12 9.6v5.2" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/><circle cx="12" cy="17.6" r="1.3" fill="currentColor"/></svg></span>
        <h3 class="efw-title" id="efw-title">WARNING!</h3>
        <span class="efw-where"></span>
      </div>
      <div class="efw-body" id="efw-body">
        <p class="efw-lead">The Max effort level is <strong>NOT</strong> recommended for anything.</p>
        <p class="efw-why">It has a strong tendency to yield less than great results and it does that at an extremely high cost.</p>
        <p class="efw-rec"><span class="efw-check" aria-hidden="true"><svg viewBox="0 0 16 16" width="16" height="16"><path d="M3.2 8.4 6.5 11.6 12.8 4.6" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg></span><span class="efw-rec-text"></span></p>
      </div>
      <div class="efw-actions">
        <button type="button" class="efw-keep"></button>
        <button type="button" class="efw-anyway">Use Max anyway</button>
      </div>
    </div>`;
  host.appendChild(wrap);
  const card = wrap.querySelector(".efw-card");
  const keep = wrap.querySelector(".efw-keep");
  const anyway = wrap.querySelector(".efw-anyway");
  maxWarn = { wrap, card, keep, anyway, who: null, open: false, leaving: 0 };
  const finish = (useMax) => {
    if (!maxWarn.open) return;
    const who = maxWarn.who;
    maxWarn.open = false;
    window.removeEventListener("keydown", onKey, true);
    wrap.classList.remove("is-open");
    wrap.classList.add("is-leaving");
    maxWarn.leaving = setTimeout(() => {
      maxWarn.leaving = 0;
      wrap.hidden = true;
      wrap.classList.remove("is-leaving");
    }, 180);
    const ef = el(who === "rich" ? "ef-rich" : "ef-stu");
    ef.classList.remove("is-warned");
    if (useMax) {
      maxKept.add(`${who}_${modelDraft[who]}`);
      holdModelDraft();
      ef.querySelector('.ef-step[data-l="max"]').focus({ preventScroll: true });
    } else {
      pickEffort(who, EFFORT_DEFAULT[who][modelDraft[who]], true);
    }
  };
  const onKey = (e) => {
    if (!maxWarn.open) return;
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopImmediatePropagation();
      finish(false);
    } else if (e.key === "Tab") {
      // Two buttons, and the focus stays on them while the warning is up.
      e.preventDefault();
      e.stopImmediatePropagation();
      (document.activeElement === keep ? anyway : keep).focus();
    }
  };
  maxWarn.onKey = onKey;
  keep.addEventListener("click", () => finish(false));
  anyway.addEventListener("click", () => finish(true));
  wrap.querySelector(".efw-scrim").addEventListener("click", () => finish(false));
  return maxWarn;
}
function warnMax(who) {
  const w = maxWarnDialog();
  if (w.open) return;
  const model = modelDraft[who];
  const rec = EFFORT_NAME[EFFORT_DEFAULT[who][model]];
  w.who = who;
  w.wrap.querySelector(".efw-where").textContent = `Effort on ${MODEL_NAME[model]}, when he ${ROW_DOES[who]}`;
  w.wrap.querySelector(".efw-rec-text").textContent = `${rec} is the recommended level here, right for nearly all kinds of work.`;
  w.keep.textContent = `Use ${rec}, the recommended level`;
  el(who === "rich" ? "ef-rich" : "ef-stu").classList.add("is-warned");
  // Max chosen again while the last warning is still leaving (the second press of a double press
  // on the veil over the Max step): that leaving ends here. Left to run out, it hid the new
  // warning 180 ms after it opened, with Escape and Tab still held by it (the nightly of
  // 2026-11-17, rich-model.js check 8).
  clearTimeout(w.leaving);
  w.leaving = 0;
  w.wrap.classList.remove("is-leaving");
  w.open = true;
  w.wrap.hidden = false;
  void w.wrap.offsetWidth;
  w.wrap.classList.add("is-open");
  window.addEventListener("keydown", w.onKey, true);
  w.keep.focus({ preventScroll: true });
}
(function initModelRows() {
  for (const seg of document.querySelectorAll("#md .seg")) {
    const who = seg.dataset.who;
    for (const opt of seg.querySelectorAll(".seg-opt")) {
      opt.addEventListener("click", () => pickModel(who, opt.dataset.v, false));
    }
    // A radio group: Tab reaches the chosen half; the arrows, Home and End move the choice.
    seg.addEventListener("keydown", (e) => {
      if (!["ArrowLeft", "ArrowUp", "ArrowRight", "ArrowDown", "Home", "End"].includes(e.key)) return;
      e.preventDefault();
      const back = e.key === "ArrowLeft" || e.key === "ArrowUp" || e.key === "Home";
      pickModel(who, back ? "opus" : "fable", true);
    });
  }
  // ROUND 86: the five steps, each a bar a little taller than the last. Press one, or press and
  // drag along them; the pointer over a step previews it (its name and what it means) before it
  // is pressed. A radio group for the keyboard: the arrows step, Home and End go to the ends.
  for (const ef of document.querySelectorAll("#md .ef")) {
    const who = ef.dataset.who;
    const steps = ef.querySelector(".ef-steps");
    // The unseen names that size the name's box (paintEffort fills them), and which side of its
    // box the name sits on: beside the label it ends where the head ends, as round 86.1 drew it;
    // on its own line under the label (a narrow column or a large Text size) it starts where the
    // label starts. Read again whenever the head changes size, which is every time the box moves
    // onto or off a line of its own; the side changes no size, so one read settles it.
    const box = ef.querySelector(".ef-name-box");
    for (let i = 0; i < EFFORT_LEVELS.length; i++) {
      const size = document.createElement("span");
      size.className = "ef-size";
      box.appendChild(size);
    }
    const head = ef.querySelector(".ef-head");
    const label = ef.querySelector(".ef-label");
    new ResizeObserver(() => {
      if (!head.getClientRects().length) return;
      ef.classList.toggle("is-stacked", box.getBoundingClientRect().top >= label.getBoundingClientRect().bottom - 1);
    }).observe(head);
    EFFORT_LEVELS.forEach((level, i) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "ef-step";
      b.dataset.l = level;
      b.id = `ef-${who}-${level}`;
      b.style.setProperty("--i", String(i));
      b.setAttribute("role", "radio");
      b.setAttribute("aria-label", EFFORT_NAME[level]);
      b.setAttribute("aria-checked", "false");
      b.tabIndex = -1;
      const bar = document.createElement("span");
      bar.className = "ef-bar";
      bar.setAttribute("aria-hidden", "true");
      b.appendChild(bar);
      // ROUND 86.1: Max carries a warning mark before anyone presses it, and says so to a screen reader.
      if (level === "max") {
        b.setAttribute("aria-label", "Max, not recommended");
        const mark = document.createElement("span");
        mark.className = "ef-max-mark";
        mark.setAttribute("aria-hidden", "true");
        mark.innerHTML = '<svg viewBox="0 0 24 24" width="18" height="18"><path d="M12 3.6 2.4 20.2h19.2L12 3.6Z" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linejoin="round"/><path d="M12 9.8v4.6" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/><circle cx="12" cy="17.3" r="1.35" fill="currentColor"/></svg>';
        b.appendChild(mark);
      }
      // THE APP, NOT THE ROUND: a press that arrives as a click alone (VoiceOver's press on the
      // step, or anything else that activates a control without a pointer) chooses the level
      // too. The round's steps listened to the pointer and the keys only, so such a press did
      // nothing. After a pointer press the level is already chosen and this changes nothing.
      b.addEventListener("click", () => {
        if (modelDraft.effort[who][modelDraft[who]] === level) return;
        pickEffort(who, level, true);
        if (level === "max") warnMax(who);
      });
      steps.appendChild(b);
    });
    const levelAt = (x) => {
      const r = steps.getBoundingClientRect();
      const i = Math.max(0, Math.min(4, Math.floor(((x - r.left) / r.width) * 5)));
      return EFFORT_LEVELS[i];
    };
    let dragging = false;
    // ROUND 86.1: the level the press started from, so the Max warning opens when the press
    // ends on Max having started elsewhere (never in the middle of a drag).
    let pressFrom = null;
    steps.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return;
      dragging = true;
      pressFrom = modelDraft.effort[who][modelDraft[who]];
      steps.setPointerCapture(e.pointerId);
      pickEffort(who, levelAt(e.clientX), false);
      e.preventDefault();
      const top = steps.querySelector(".ef-step.is-top");
      if (top) top.focus({ preventScroll: true });
    });
    steps.addEventListener("pointermove", (e) => {
      const level = levelAt(e.clientX);
      if (dragging) {
        if (level !== modelDraft.effort[who][modelDraft[who]]) pickEffort(who, level, true);
        return;
      }
      if (e.pointerType === "mouse" && effortPreview[who] !== level) {
        effortPreview[who] = level;
        paintModelRows(null);
      }
    });
    const endDrag = (e) => {
      const was = dragging;
      dragging = false;
      if (was && e.type === "pointerup" && pressFrom !== "max" && modelDraft.effort[who][modelDraft[who]] === "max") warnMax(who);
      pressFrom = null;
    };
    steps.addEventListener("pointerup", endDrag);
    steps.addEventListener("pointercancel", endDrag);
    steps.addEventListener("pointerleave", () => {
      if (dragging || !effortPreview[who]) return;
      effortPreview[who] = null;
      paintModelRows(null);
    });
    steps.addEventListener("keydown", (e) => {
      const keys = ["ArrowLeft", "ArrowUp", "ArrowRight", "ArrowDown", "Home", "End"];
      if (!keys.includes(e.key)) return;
      e.preventDefault();
      const cur = EFFORT_LEVELS.indexOf(modelDraft.effort[who][modelDraft[who]]);
      let next = cur;
      if (e.key === "Home") next = 0;
      else if (e.key === "End") next = 4;
      else if (e.key === "ArrowLeft" || e.key === "ArrowDown") next = Math.max(0, cur - 1);
      else next = Math.min(4, cur + 1);
      pickEffort(who, EFFORT_LEVELS[next], true);
      if (next === 4 && cur !== 4) warnMax(who); // ROUND 86.1
    });
  }
  paintModelRows(null);
})();
/// The save the last close sent, until it settles. A read waits for it, so reopening
/// Preferences while a save is still on its way can never read the store from before it and
/// paint the old choice back (second review, rv-20261011T040418Z: "persisted=fable; reopened
/// row=opus").
let modelSaving = Promise.resolve();
function sameChoice(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}
let fableQuota = null;
let savingFable = false;

function formatFableReset(at) {
  return new Intl.DateTimeFormat("en-US", { weekday: "short", hour: "numeric", minute: "2-digit" })
    .format(new Date(at));
}

function activeFablePeriod(view) {
  return view?.active?.[view.account];
}

function updateFableQuota(next) {
  if (!next) return;
  if (deferWhilePressed(el("fable-setting"), () => updateFableQuota(next))) return;
  const changed = JSON.stringify(fableQuota?.changes) !== JSON.stringify(next.changes);
  const period = activeFablePeriod(next);
  const switched = !!period !== !!activeFablePeriod(fableQuota);
  fableQuota = next;
  if (switched) window.RichProfile.renderWork();
  const estimated = period?.estimateBasedOn != null;
  const stayedOnFable = next.enabled && next.mode === "otherAccountFirst"
    && next.changes?.at(-1)?.reason === "otherAccountWithFable"
    && next.changes.at(-1).account === next.account;
  const namedAccount = next.mode === "otherAccountFirst" && next.accountLabel;
  const note = el("fable-composer-status");
  note.hidden = !period && !stayedOnFable;
  note.textContent = period?.departing ? "On Opus while moving accounts"
    : estimated ? "On Opus while Fable usage is checked"
    : period ? (namedAccount ? namedAccount + ", on Opus until " : "On Opus until ") + formatFableReset(period.resetsAt)
    : stayedOnFable ? namedAccount + ", on Fable" : "";
  el("fable-setting").hidden = false;
  el("fable-switch").setAttribute("aria-checked", String(next.enabled));
  const otherAccount = next.canUseOtherAccount === true;
  const accountFirst = otherAccount && next.mode === "otherAccountFirst";
  el("fable-mode-opus").checked = !accountFirst;
  el("fable-mode-opus").disabled = !next.enabled;
  el("fable-mode-account").checked = accountFirst;
  el("fable-mode-account").disabled = !next.enabled || !otherAccount;
  el("fable-mode-account-detail").hidden = !otherAccount;
  el("fable-one-account").hidden = otherAccount;
  el("fable-add-account").hidden = otherAccount;
  const modelLine = el("fable-model-state");
  modelLine.hidden = !period;
  modelLine.textContent = period?.departing ? "Rich is on Opus while moving accounts."
    : estimated ? "Rich is on Opus while Fable usage is checked."
    : period ? "Rich is on Opus until " + formatFableReset(period.resetsAt) + ". Your model choice stays saved." : "";
  if (changed) scheduleRender();
}

function renderFableMarkers(turns) {
  for (const change of fableQuota?.changes || []) {
    if (change.threadId !== activeThreadId) continue;
    const marker = document.createElement("p");
    marker.className = "fable-conversation-marker";
    if (change.reason === "otherAccountWithFable") {
      marker.textContent = "Now on " + change.accountLabel + ". Still on Fable.";
    } else if (change.reason === "otherAccountWithOpus") {
      marker.textContent = "Now on " + change.accountLabel + ", on Opus. Back on Fable " + formatFableReset(change.resetsAt) + ".";
    } else if (change.reason === "estimatedUsage") {
      marker.textContent = "On Opus while Fable usage is checked.";
    } else if (change.reason === "fableRoomConfirmed") {
      marker.textContent = "Back on Fable. There’s still quota left.";
    } else if (change.onOpus) {
      marker.textContent = "Now on Opus. Fable is almost used up. Back on Fable " + formatFableReset(change.resetsAt) + ".";
    } else {
      marker.textContent = change.at >= change.resetsAt ? "Back on Fable. Your Fable quota has reset." : "Automatic model switching is off.";
    }
    const after = turns.find(turn => (turn.record?.startedAt ?? turn.user?.createdAt ?? turn.stream[0]?.createdAt ?? 0) >= change.at);
    const anchor = after && messagesEl.querySelector(".tl-turn[data-turn-id=" + CSS.escape(after.turnId) + "]");
    messagesEl.insertBefore(marker, anchor || null);
  }
}

Bridge.listen("rich://fable-quota-switch", ({ payload }) => updateFableQuota(payload));
async function saveFableSettings(enabled, mode) {
  if (savingFable || !fableQuota) return;
  savingFable = true;
  const button = el("fable-switch");
  const feedback = el("fable-feedback");
  button.setAttribute("aria-busy", "true");
  feedback.hidden = true;
  try {
    const next = await Bridge.invoke("set_fable_quota_switch", { enabled, ...(mode && { mode }) });
    updateFableQuota(next?.fableSwitch);
  } catch (_) {
    updateFableQuota(fableQuota);
    feedback.textContent = "Could not save the Fable switch.";
    feedback.hidden = false;
  } finally {
    button.removeAttribute("aria-busy");
    savingFable = false;
  }
}
el("fable-switch").addEventListener("click", () => {
  if (fableQuota) saveFableSettings(!fableQuota.enabled);
});
el("fable-option").addEventListener("change", event => {
  if (fableQuota && event.target.name === "fable-mode") saveFableSettings(fableQuota.enabled, event.target.value);
});
el("fable-add-account").addEventListener("click", () => window.RichAccounts.open({ add: true }));

/// Read the stored choice. Paints it only while nothing has been picked since Preferences
/// opened, so a slow answer never overwrites a click.
async function syncModelsFromBackend() {
  try {
    await modelSaving;
    const stored = await Bridge.invoke("get_lease_models");
    updateFableQuota(stored?.fableSwitch);
    const untouched = sameChoice(modelDraft, modelSaved);
    modelSaved = {
      rich: modelValue(stored && stored.rich, "rich"),
      stu: modelValue(stored && stored.stu, "stu"),
      effort: effortCopy(stored && stored.effort),
    };
    if (untouched || !settingsPanelOpen()) {
      modelDraft = choiceCopy(modelSaved);
      paintModelRows(null);
    }
  } catch (_e) {
    // Unwired or unreadable: the rows keep what they show, which is the last known choice.
  }
}
/// One line per row whose model or effort now differs, in the row's words.
function modelToast(next, before) {
  const lines = [];
  for (const who of ["rich", "stu"]) {
    const m = next[who];
    const was = before[who];
    if (m === was && next.effort[who][m] === before.effort[who][was]) continue;
    const pair = `on ${MODEL_NAME[m]} at ${effortWords(next.effort[who][m])}`;
    // ROUND 86.1: a saved Max is named as not recommended in the line on close, too.
    const notRec = next.effort[who][m] === "max" ? ", which is not recommended" : "";
    lines.push(rowIsDefault(next, who) ? `Rich ${ROW_DOES[who]} ${pair} again, the default.` : `Rich now ${ROW_DOES[who]} ${pair}${notRec}.`);
  }
  if (lines.length === 0) lines.push("Rich's effort for the model he is not on is saved for when you switch to it.");
  return lines.join(" ");
}
/// Preferences is closing: save and apply what it shows, and say what is now true. Nothing to
/// do when it shows what is already saved, which is also the only case with no toast.
function commitModelChoice() {
  effortPreview.rich = effortPreview.stu = null;
  const next = choiceCopy(modelDraft);
  const chosen = [...modelPressed].sort();
  modelPressed = new Set();
  const moved = !sameChoice(next, modelSaved);
  if (!moved && chosen.length === 0) return;
  const before = modelSaved;
  modelSaved = next;
  modelSaving = Bridge.invoke("set_lease_models", { rich: next.rich, stu: next.stu, effort: next.effort, chosen })
    .then(() => {
      // Pressed and left as it was: saved as his choice, and nothing in use changed to announce.
      if (moved && window.RichSettings) window.RichSettings.toast(modelToast(next, before));
    })
    .catch(() => {
      // Not saved: the leases keep the model they are on, and the rows go back to say so —
      // unless Preferences was reopened and a row picked since, which is a newer choice.
      modelSaved = before;
      if (sameChoice(modelDraft, next)) {
        modelDraft = choiceCopy(before);
        paintModelRows(null);
      }
      if (window.RichSettings) window.RichSettings.toast("Rich's model and effort could not be saved, so nothing changed.");
    });
}

/// Whether the one Settings panel is open (round 27). Rich's model is HELD while it is.
function settingsPanelOpen() {
  const menu = document.getElementById("set-menu");
  return !!menu && !menu.hidden;
}
/// The Settings panel is opening: it shows the SAVED model choice, and re-reads the retention
/// window and the model choice, not just at boot: both can be changed by editing
/// `config.json`, and this panel is the only screen that claims to say what they are — a stale
/// claim about a setting is worse than no claim. Each read is one command over a file of a few
/// hundred bytes, on an explicit click.
function onSettingsOpen() {
  effortPreview.rich = effortPreview.stu = null;
  maxKept.clear();
  maxFrom.clear();
  modelDraft = choiceCopy(modelSaved);
  paintModelRows(null);
  syncRetentionFromBackend();
  syncModelsFromBackend();
}
/// ROUND 27: ONE SETTINGS, REACHED ONE WAY. What the rail gear's Preferences held (Rich's
/// model, interruptions, stored output, the technical view's hint, the name field and the
/// splash screen's row) is handed to the panel `settings-button.js` builds, which places each part
/// where the round's NOTES.md puts it. Every close of that panel saves and applies the model
/// choice (round 23), whichever way it closes: the button, Escape, a click outside.
if (settingsPartsEl) {
  const parts = {};
  for (const node of Array.from(settingsPartsEl.children)) {
    if (node.dataset.settingsPart) parts[node.dataset.settingsPart] = node;
  }
  window.RichSettings.registerPreferences({ parts, onOpen: onSettingsOpen, onClose: commitModelChoice });
  // Once the panel holds every part, the holder goes, rather than staying in the document as a
  // hidden panel with nothing in it. The panel is mounted at DOMContentLoaded (settings-button.js
  // runs before this file and registered its listener first), so that is when the holder empties.
  const dropEmptyHolder = () => {
    if (!settingsPartsEl.children.length) settingsPartsEl.remove();
  };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", dropEmptyHolder);
  else dropEmptyHolder();
}

// ---------------------------------------------------------------------------------------
// The splash screen's sound switch (CEO, 2026-11-14).
//
// This row was the splash screen's off switch. His words: "We now also need to remove the
// settings toggle for disabling the splash screen. Because the splash screen is now needed for
// the illusion of a super-fast app launch", and "that same switch can be replaced with the
// switch for switching off the sound in the splash screen". So the row stays where it was and
// switches the sound, which is on unless he turns it off.
//
// ONE STATE, TWO PLACES THAT SHOW IT: this row and the gallery's own ("Your openings"). Both
// go through `RichOpeningsPage.setSound`, which writes the durable setting (`set_opening_sound`)
// and keeps the other in step. What it is at launch came with the page (`openings.js`'s record,
// put there by the shell), so the row paints right without waiting for a command.
// ---------------------------------------------------------------------------------------
const splashSoundToggle = el("splash-sound");
if (splashSoundToggle && window.RichOpenings) {
  splashSoundToggle.checked = window.RichOpenings.sound.on();
  splashSoundToggle.addEventListener("change", () => {
    if (window.RichOpeningsPage) window.RichOpeningsPage.setSound(splashSoundToggle.checked);
  });
}
/// Tell the durable store the surface has been seen. Idempotent on the Rust side — only the
/// first call in a store's life touches the disk — and it is the zero point time-to-disable
/// is measured from. MEASUREMENT, never display: nothing reads it back to the CEO.
///
/// It also pushes the id that was drawn onto the launch record's RECENCY RING (CEO,
/// 2026-08-31): remembering only the last one prevents an immediate repeat and nothing else,
/// so a draw can show the same three all week and still never repeat back-to-back. The id
/// comes from `state.variationId`, which is set where the node is inserted, so the ring
/// holds what was ON SCREEN rather than what was chosen — `splash.js` has three paths that
/// choose and then decline to render, and all three leave `shown` false.
function noteSplashShown() {
  if (!window.RichSplash || !window.RichSplash.state.shown) return;
  Bridge.invoke("splash_note_shown").catch(() => {});
  const id = window.RichSplash.state.variationId;
  if (id) Bridge.invoke("launch_note_splash_shown", { id }).catch(() => {});
}

/// THE LAUNCH RECORD, read once at boot and put where the reward logic will find it.
///
/// **The offset is computed HERE and passed in**, because this is the only layer in the
/// process that knows what "local" means. The CEO ruled that every timestamp is stored as
/// UTC epoch millis and every bucket — today, this week, month, year — is computed against
/// his LOCAL calendar at read time: the market is US founder-CEOs whose evening is already
/// tomorrow in UTC, so UTC bucketing would mis-date the commonest usage moment every day.
/// `getTimezoneOffset()` is minutes to ADD to local to get UTC, i.e. +420 in California, so
/// it is negated into the offset-from-UTC-positive-east that `launch.rs` takes.
///
/// **NOTHING RENDERS THIS.** §5 of the splash design bans every counter, streak and score
/// from the CEO's screen, and this changes nothing he can see. It is the record the reward
/// selection will read, wired ahead of that logic existing — which is the same shape the
/// company-name plumbing landed in.
async function readLaunchRecord() {
  const utcOffsetMinutes = -new Date().getTimezoneOffset();
  const record = await invokeQuiet("launch_state", { utcOffsetMinutes });
  window.RichLaunch = record || { kind: null, counts: null, readable: false };
}

// ---------------------------------------------------------------------------------------
// PER-THREAD LIVE STATUS (§3.2)
//
// Appended listeners, registered ALONGSIDE the render listeners above rather than folded
// into them: those return early when the event is not for the selected thread (correct —
// they drive the visible conversation), which is exactly why background threads need their
// own bookkeeping. Keeping them separate also means the timeline work landing in the
// listeners above does not have to reason about the rail.
//
// Every write below is driven by a POSITIVE event from the spine. Nothing here starts,
// clears or ages a status on a timer, and nothing infers a state from silence.
// ---------------------------------------------------------------------------------------
Bridge.listen("rich://turn-started", ({ payload }) => {
  liveStatus.set(payload.threadId, "working");
  renderRail();
});
Bridge.listen("rich://turn-completed", ({ payload }) => {
  liveStatus.delete(payload.threadId);
  if (!threadRow(payload.threadId)?.chat && payload.threadId !== activeThreadId) liveStatus.set(payload.threadId, "unseen");
  if (Bridge.isMock) refreshNavigation();
  else renderRail();
});
Bridge.listen("rich://turn-error", ({ payload }) => {
  liveStatus.delete(payload.threadId);
  if (!threadRow(payload.threadId)?.chat && payload.threadId !== activeThreadId) liveStatus.set(payload.threadId, "failed");
  if (Bridge.isMock) refreshNavigation();
  else renderRail();
});
Bridge.listen("rich://chat-list-changed", ({ payload }) => {
  if (payload) applyNavigationSnapshot(payload);
  else refreshNavigation();
});
window.addEventListener("focus", () => {
  refreshNavigation();
  openNotificationChat();
});

let openingNotification = false;
async function openNotificationChat() {
  if (!launchLanded || openingNotification || Bridge.isMock) return;
  openingNotification = true;
  try {
    const id = await invokeQuiet("take_chat_notification_target");
    if (!id) return;
    if (!threadRow(id)) await refreshNavigation();
    if (!threadRow(id)) return;
    const opening = openThread(id, { reopen: true });
    if (homeIsUp()) window.RichHome.hide("switch");
    await opening;
  } finally {
    openingNotification = false;
  }
}
Bridge.listen("rich://open-chat-notification", openNotificationChat);

Bridge.listen("rich://richdesktop-chat", async ({ payload }) => {
  if (typeof payload?.id !== "string" || Date.now() >= payload.expiresAt) return;
  const answer = (accepted, needsConfirmation = false, state = null) => Bridge.invoke("richdesktop_chat_reply", {
    id: payload.id, result: { accepted, needsConfirmation, state },
  }).catch(() => {});
  const target = payload.target;
  if (!target) {
    if (!activeThreadId || !threadRow(activeThreadId) || mainView !== "conversation") return answer(false);
    return answer(true, false, { thread: activeThreadId, ...window.RichOutput?.desktopState() });
  }
  if (!threadRow(target.thread)) return answer(false);
  const changing = activeThreadId !== target.thread || mainView !== "conversation";
  if (changing && (activeThreadId || draftEntityId || launchCreating) && !payload.explicit) return answer(false, true);
  // Let the chat retain ownership while the composer or an app operation is in use.
  if ((changing || target.output != null) && (anyLiveTurn() || voiceMode || inputEl.value.trim())) {
    return answer(false, changing);
  }
  if (changing) {
    if (homeIsUp()) window.RichHome.hide("switch");
    await openThread(target.thread);
  }
  if (activeThreadId !== target.thread || Date.now() >= payload.expiresAt) return answer(false);
  if (target.output != null) {
    const restored = await window.RichOutput?.restoreDesktop(target.thread, target.output, target.startMs,
      () => activeThreadId === target.thread && Date.now() < payload.expiresAt);
    if (!restored) return answer(false);
  }
  return answer(true);
});

// ---------------------------------------------------------------------------------------
// Thread context menu — rename, pin, archive (§3.1)
//
// All three are SHELL state (src-tauri/src/nav.rs), not ledger events: §25 requires them to
// "work without changing context authority", and the ledger is evidence. A rename is a
// display override; the thread's title in the durable record is untouched and still shown
// as the original when renaming. An archived thread keeps the exact entity home it always
// had — archive changes which list it appears in, nothing else.
// ---------------------------------------------------------------------------------------
function closeThreadMenu() {
  threadMenuEl.hidden = true;
  threadMenuEl.innerHTML = "";
}

function openThreadMenu(row, anchor, at) {
  if (!row) return;
  closeThreadMenu();
  const add = (label, onClick) => {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "menu-item";
    b.setAttribute("role", "menuitem");
    b.textContent = label;
    b.addEventListener("click", async () => {
      closeThreadMenu();
      await onClick();
    });
    threadMenuEl.appendChild(b);
  };

  // In place, in the chat's own row (round 35). `window.prompt` was here, and the app's
  // WebView answers it with nothing, so Rename did nothing (nightly 68 walk).
  add("Rename…", () => startRename(row, anchor.closest(".nav-thread-row")));
  add(row.pinned ? "Unpin" : "Pin", async () => {
    if (!await saveNavChange("set_thread_pinned", { threadId: row.id, pinned: !row.pinned })) return;
    if (row.pinned) window.RichChatList.offerUndo("Unpinned.", async () => {
      await saveNavChange("set_thread_pinned", { threadId: row.id, pinned: true });
      await refreshNavigation();
    });
    await refreshNavigation();
  });
  window.RichChatList.menuItems(row, add, anchor, at);
  add(row.archived ? "Restore from archive" : "Archive", async () => {
    if (!await saveNavChange("set_thread_archived", { threadId: row.id, archived: !row.archived })) return;
    if (!row.archived) window.RichChatList.offerUndo("Archived.", async () => {
      await saveNavChange("set_thread_archived", { threadId: row.id, archived: false });
      await refreshNavigation();
    });
    await refreshNavigation();
  });

  const r = anchor.getBoundingClientRect();
  threadMenuEl.hidden = false;
  if (at) {
    // A right-click opens the menu at the pointer, kept inside the window.
    const maxTop = window.innerHeight - threadMenuEl.offsetHeight - 4;
    threadMenuEl.style.top = Math.round(Math.max(0, Math.min(at.y, maxTop))) + "px";
    threadMenuEl.style.left = Math.round(Math.min(at.x, window.innerWidth - 200)) + "px";
  } else {
    threadMenuEl.style.top = Math.round(Math.max(0, Math.min(r.bottom + 4, window.innerHeight - threadMenuEl.offsetHeight - 4))) + "px";
    threadMenuEl.style.left = Math.round(Math.min(r.left, window.innerWidth - 200)) + "px";
  }
  const first = threadMenuEl.querySelector(".menu-item");
  if (first) first.focus();
}

document.addEventListener("click", (e) => {
  if (!threadMenuEl.hidden && !threadMenuEl.contains(e.target)) closeThreadMenu();
});
// A right-click elsewhere closes it too; a right-click on another row reopens it for that row.
document.addEventListener("contextmenu", (e) => {
  if (threadMenuEl.hidden || threadMenuEl.contains(e.target)) return;
  if (!(e.target instanceof Element && e.target.closest(".nav-thread-row"))) closeThreadMenu();
});

// A pin, archive, rename or company move that could not be saved is SAID in the rail
// (nav.rs `persist` refuses over an unreadable navigation file). A success clears the note.
// Returns whether the change was saved.
async function saveNavChange(cmd, args) {
  const note = document.getElementById("nav-save-note");
  try {
    await Bridge.invoke(cmd, args);
    note.hidden = true;
    note.textContent = "";
    return true;
  } catch (e) {
    const text = typeof e === "string" ? e : e && e.message;
    if (text) {
      note.textContent = text.charAt(0).toUpperCase() + text.slice(1) + ".";
      note.hidden = false;
    }
    return false;
  }
}

// ---- renaming a chat, in place (round 35) ----------------------------------------------
//
// CEO, 2026-10-19: "And of course, the user is free to manually change that thread title any
// time they want." Round 35 (approved 2026-10-20) is the design: the row becomes a field with
// the title selected and a hint under it; Enter or clicking away saves, Escape cancels, an
// empty title is never saved. nav.rs `rename_thread` would take an empty title as "remove the
// override", so this field never sends one. At most `TITLE_MAX_LEN` (nav.rs, 200) characters.
const RENAME_MAX_LEN = 200;
const RENAME_HINT = "<kbd>Enter</kbd> to save · <kbd>Esc</kbd> to cancel";
const RENAME_REFUSAL =
  'A chat needs a name.<span class="nav-rename-sub"><kbd>Esc</kbd> keeps the old one.</span>';

function startRename(row, wrap) {
  if (!wrap || !wrap.isConnected) return;
  // The title as it is now, by thread ID: a row on screen may have been built from an older
  // navigation tree (the company overview is not redrawn by every refresh).
  row = threadRow(row.id) || row;
  if (renaming) finishRename("save", false);
  if (renaming) return; // the open one was empty and was refused; it stays the one being named
  const li = wrap.parentElement;
  // Where the title's first letter sits now, so the field's text starts on the same pixel.
  const titleLeft = wrap.querySelector(".nav-thread-title").getBoundingClientRect().left;
  wrap.classList.add("is-renaming");
  wrap.classList.remove("is-renamed", "is-refused");

  const box = document.createElement("div");
  box.className = "nav-rename";
  const input = document.createElement("input");
  input.type = "text";
  input.className = "nav-rename-input";
  input.value = row.display_title;
  input.maxLength = RENAME_MAX_LEN;
  input.spellcheck = false;
  input.autocomplete = "off";
  input.setAttribute("aria-label", "Chat name");
  const noteId = "rename-note-" + row.id;
  input.setAttribute("aria-describedby", noteId);
  box.appendChild(input);
  wrap.insertBefore(box, wrap.firstChild);

  const note = document.createElement("p");
  note.className = "nav-rename-note";
  note.id = noteId;
  note.setAttribute("aria-live", "polite");
  note.innerHTML = RENAME_HINT;
  li.appendChild(note);

  renaming = { row, wrap, li, box, input, note, before: row.display_title };

  const cs = getComputedStyle(input);
  const textLeft = input.getBoundingClientRect().left + parseFloat(cs.borderLeftWidth) + parseFloat(cs.paddingLeft);
  input.style.paddingLeft = Math.max(2, parseFloat(cs.paddingLeft) + (titleLeft - textLeft)) + "px";
  note.style.marginLeft = Math.max(0, titleLeft - li.getBoundingClientRect().left) + "px";

  input.addEventListener("keydown", (e) => {
    if (e.isComposing) return;
    if (e.key === "Enter") {
      e.preventDefault();
      finishRename("save", true);
    } else if (e.key === "Escape") {
      // Stopped here so the window's Escape does not also close something else.
      e.preventDefault();
      e.stopPropagation();
      finishRename("cancel", true);
    } else if (e.key === "ArrowUp" || e.key === "ArrowDown") {
      // The rail moves focus between rows on these; in the field they stay the field's.
      e.stopPropagation();
    }
  });
  input.addEventListener("input", () => {
    if (input.getAttribute("aria-invalid") === "true") showRenameHint();
  });
  input.addEventListener("blur", () => {
    // Clicking away saves; clicking away from an empty field puts the old title back. A window
    // that merely lost focus to another app keeps the field open for when he comes back.
    if (!renaming || renaming.input !== input || !document.hasFocus()) return;
    finishRename(input.value.trim() ? "save" : "cancel", false);
  });

  input.focus();
  input.select();
}

function showRenameHint() {
  renaming.input.removeAttribute("aria-invalid");
  renaming.note.classList.remove("is-refusal");
  renaming.note.removeAttribute("role");
  renaming.note.innerHTML = RENAME_HINT;
}

function refuseRename() {
  const r = renaming;
  r.input.setAttribute("aria-invalid", "true");
  r.note.classList.add("is-refusal");
  r.note.setAttribute("role", "alert");
  r.note.innerHTML = RENAME_REFUSAL;
  r.wrap.classList.remove("is-refused");
  void r.wrap.offsetWidth;
  r.wrap.classList.add("is-refused");
  r.input.focus();
}

async function finishRename(how, refocus) {
  const r = renaming;
  if (!r) return;
  const next = r.input.value.trim();
  if (how === "save" && !next) {
    refuseRename();
    return;
  }
  renaming = null;
  r.box.remove();
  r.note.remove();
  r.wrap.classList.remove("is-renaming", "is-refused");
  const id = r.row.id;
  // The list the field was in: the rail, or one of the company overview's two lists.
  const home = r.wrap.closest("#entity-view-attention-list, #entity-view-thread-list") || railNavEl;
  const changed = how === "save" && next !== r.before;
  if (changed) showRenamed(r, next);
  if (refocus) r.wrap.querySelector(".nav-thread").focus();
  const stale = railStaleWhileRenaming;
  railStaleWhileRenaming = false;
  if (changed) {
    if (!(await saveNavChange("rename_thread", { threadId: id, title: next }))) renamedThread = null;
    await refreshNavigation();
  } else if (stale) {
    renderRail();
  } else {
    return;
  }
  // Every copy of the chat's row carries the title the store now has: the rail was rebuilt
  // above, and an open company overview lists the same chat again.
  if (mainView === "entity") renderEntityRows();
  // A rebuilt list drew a new row; the keyboard comes back to it, unless he has moved on.
  if (refocus && (!document.activeElement || document.activeElement === document.body)) {
    const btn = home.querySelector(`.nav-thread[data-thread-id="${CSS.escape(id)}"]`);
    if (btn) btn.focus();
  }
}

/// The new title, on screen at once: in the row with its gold light, and in the header above
/// the chat when it is the chat on screen. The save and the rebuild that follow redraw it from
/// the store, so a save that fails puts the old title back and says why (`saveNavChange`).
function showRenamed(r, title) {
  const before = r.row.display_title;
  r.row.display_title = title;
  const btn = r.wrap.querySelector(".nav-thread");
  r.wrap.querySelector(".nav-thread-title").textContent = title;
  btn.title = title;
  const label = btn.getAttribute("aria-label") || "";
  if (label.startsWith(before)) btn.setAttribute("aria-label", title + label.slice(before.length));
  r.wrap.querySelector(".nav-thread-more").setAttribute("aria-label", "Actions for " + title);
  renamedThread = { id: r.row.id, at: Date.now() };
  r.wrap.style.removeProperty("--arrival-delay");
  r.wrap.classList.remove("is-renamed");
  void r.wrap.offsetWidth;
  r.wrap.classList.add("is-renamed");
  const shown = scopeThreadEl.textContent;
  renderScopeHeader();
  if (scopeThreadEl.textContent !== shown) {
    scopeThreadEl.classList.remove("is-renamed");
    void scopeThreadEl.offsetWidth;
    scopeThreadEl.classList.add("is-renamed");
  }
}

async function invokeQuiet(cmd, args) {
  try {
    return await Bridge.invoke(cmd, args);
  } catch (_e) {
    // Unwired (the mock harness) or a genuine write failure. Never fabricate success —
    // the next `navigation_tree` refresh renders whatever actually persisted.
    return null;
  }
}

async function toggleEntityCollapsed(entityId) {
  const collapsed = !isCollapsed(entityId);
  if (navPrefs) {
    const list = navPrefs.collapsed_entities.filter((x) => x !== entityId);
    if (collapsed) list.push(entityId);
    navPrefs.collapsed_entities = list;
  }
  renderRail();
  await invokeQuiet("set_entity_collapsed", { entityId, collapsed });
}

// ---------------------------------------------------------------------------------------
// Entity picker (§3.3) — asked BEFORE the first message, never defaulted (§21).
// ---------------------------------------------------------------------------------------
let entityPickerCancel = null;
let entityPickerResolve = null;
/// Whether the picker on screen asks which company ONE conversation is for (the thread question),
/// as opposed to the first-run question about this copy of Rich.
let entityPickerAsksThread = false;

/// THE TITLE FOR EACH OF THE PICKER'S TWO JOBS, and they are two jobs rather than one.
///
/// `THREAD` is what "+ New thread" has always asked: which company is THIS conversation
/// for. `COMPANY` is the launch-time question that had no surface at all until this pass —
/// which company is this COPY of Rich for — and it is the one a double-clicked bundle is
/// always in, because a Finder launch has working directory `/`, which owns no entity.
/// **"company", never "entity"** — Ray's candidate-.11 defect 3.5. `entity` is this codebase's
/// own schema word (`EntityId`, `entities.json`, `ThreadBinding::entity_id`) and every other
/// string the CEO reads says *company*: the picker's own other title, the settings row, the
/// add-a-company form, the rail. One dialog spoke the schema's language, to a non-technical
/// CEO, about the one decision this flow exists to ask him.
const PICKER_TITLE_THREAD = "Which company is this work in?";
const PICKER_TITLE_COMPANY = "Which company is this copy of Rich for?";
const PICKER_NOTE_COMPANY =
  "I'll keep everything you tell me under the company you pick and I'll remember it, so " +
  "you won't be asked again. You can change it later in Settings.";

/// The lead line above the add-a-company form, in its two states.
///
/// TWO, because the condition has two causes and they are not the same question. An install
/// with companies already listed is being offered "and one more"; an install with NO
/// companies has nothing to choose between, and the honest opening is that RichOS has not
/// been told about any of his businesses yet — not a silent, empty dialog, which is what a
/// registry-driven picker renders when the registry is empty.
const ADD_COMPANY_LEAD_FIRST =
  "I don't know about any of your companies yet. Tell me one and I'll start keeping its " +
  "work together. You can add the rest whenever you like.";
const ADD_COMPANY_LEAD_MORE = "Not one of these? Add it here.";

/// What he is told when the registry file exists and could not be read.
///
/// A DIFFERENT SENTENCE from the empty one, deliberately. "You haven't told me yet" and "you
/// told me and I can't read it" call for opposite responses, and answering the second with
/// the first would invite him to re-enter a list that is already on disk one typo away from
/// working — while quietly implying the one he wrote is gone.
function registryUnreadableLine(path) {
  return (
    "Your list of companies is saved at " + path + " and I couldn't read it just now, so " +
    "I'm not showing any, rather than showing you a wrong list. That file is fixed by " +
    "whoever set RichOS up."
  );
}

/// **WHAT A FIRST RUN ASKS, IN ORDER, ONE AT A TIME** — the nightly's D5.
///
/// `docs/verification/2026-09-17-nightly-1.2.0-20260917.1-onscreen-audit.md` §D5 walked a
/// clean install and counted what stood between the CEO and an input box:
///
///   1. the splash              — a preference, not a question (Settings → Splash screen)
///   2. the ENGINE sheet        — "There's one thing I need on this Mac"      · Not now
///   3. the CORPUS sheet        — "Where should I keep what you tell me?"     · Not now
///   4. the COMPANY question    — "Which company is this copy of Rich for?"   · NOT NOW MISSING
///   5. the interview offer     — in-thread, and the best copy of the set
///
/// **The one-at-a-time chain was already right and is unchanged.** `init` asks 2, and
/// `closeSetupSheet` hands off to 3, and `closeMemorySetup` hands off to 4 — nothing ever
/// stacks. The order is written here rather than only inferred from three handoffs in three
/// files, because a sequence nobody can read in one place is a sequence that grows a fourth
/// step nobody notices.
///
/// **What was wrong is step 4, and it was wrong by omission.** Steps 2 and 3 offer "Not
/// now"; step 4 offered nothing to press. The audit: *"which is at least inconsistent and at
/// most a wall."* A state the CEO could change, rendered apart from the control that changes
/// it, is this codebase's own named defect — `#composer-choose-company` exists because
/// `#composer-blocked` had it once already.
///
/// **Step 5's copy is the model, and the audit says so:** *"'Not now' means I'll stop
/// offering. You can start it any time by asking." — it says what the choice COSTS.* So the
/// deferral added here states its cost too, and its cost is different: the company question
/// comes back, because he cannot type until it is answered.
const FIRST_RUN_ORDER = ["engine", "corpus", "company"];

function openEntityPicker(onPick, opts) {
  endStartupChoices();
  entityPickerCancel?.();
  entityPickerCancel = null;
  // The company form is borrowed by "+ New chat or company"; closing that menu puts it back here.
  closeNewChatMenu();
  const forCompany = !!(opts && opts.forCompany);
  // ASKED ONLY WHEN THERE IS SOMETHING TO ASK. See `theOnlyCompany` for why this is the thread
  // question and not the first-run one, and why it does not contradict §21.
  if (!forCompany) {
    const only = theOnlyCompany();
    if (only) {
      onPick(only);
      return;
    }
  }
  entityPickerResolve = onPick;
  entityPickerCancel = opts?.onCancel || null;
  entityPickerAsksThread = !forCompany;
  entityPickerTitleEl.textContent = forCompany ? PICKER_TITLE_COMPANY : PICKER_TITLE_THREAD;
  entityPickerNoteEl.textContent = forCompany ? PICKER_NOTE_COMPANY : "Use ↑ or ↓ to choose a company, then press Return.";
  entityPickerNoteEl.hidden = !forCompany && !opts?.keepComposer;
  // THE DEFERRAL, on the first-run question only — see the markup's own note. `forCompany`
  // is the same flag that decides the title, the note and the add-a-company form, so the
  // four cannot come apart.
  entityPickerDeferEl.hidden = !forCompany;
  entityPickerDeferNoteEl.hidden = !forCompany;
  // THE ADD FORM, and only for the question where "none of these" is a true answer.
  // Choosing which company ONE thread is for is a choice among companies he has; being
  // asked which company this COPY of Rich is for is the question a first launch asks, and
  // before 2026-09-04 it had no answer at all for anyone but the app's author.
  entityAddEl.hidden = !forCompany;
  if (forCompany) {
    const unreadable = entityChoice && entityChoice.registrySource === "unreadable";
    const path = (entityChoice && entityChoice.registryPath) || "";
    entityAddLeadEl.textContent = unreadable
      ? registryUnreadableLine(path)
      : navTree.groups.length
        ? ADD_COMPANY_LEAD_MORE
        : ADD_COMPANY_LEAD_FIRST;
    entityAddErrorEl.hidden = true;
    entityAddErrorEl.textContent = "";
  }
  entityPickerListEl.innerHTML = "";
  for (const group of orderedCompanyGroups()) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "picker-item";
    b.dataset.company = group.entity.id;
    b.setAttribute("role", "option");
    b.setAttribute("aria-selected", "false");
    const name = document.createElement("span");
    name.className = "picker-name";
    name.textContent = group.entity.display_name;
    b.appendChild(name);
    const meta = document.createElement("span");
    meta.className = "picker-meta";
    meta.textContent = threadCountLabel(companyRowCount(group));
    b.appendChild(meta);
    b.addEventListener("click", () => {
      const pick = entityPickerResolve;
      entityPickerCancel = null;
      closeEntityPicker();
      if (pick) pick(group.entity.id);
    });
    entityPickerListEl.appendChild(b);
  }
  entityPickerEl.hidden = false;
  // This question can arrive between two keystrokes, even just after Return
  // emptied the box. Typing must never activate the first company.
  if (opts?.keepComposer && entityPickerListEl.childElementCount) {
    const rows = Array.from(entityPickerListEl.children);
    rows.forEach((row, i) => { row.id = "startup-company-" + i; });
    startupChoices = { selected: null };
    inputEl.setAttribute("aria-controls", entityPickerListEl.id);
    inputEl.focus({ preventScroll: true });
    return;
  }
  // FOCUS GOES WHERE THE ANSWER IS. With companies listed that is the first row; with none
  // listed the first row does not exist, and focusing nothing would leave a person looking
  // at a dialog with no obvious way in — which is the same class of defect as the composer
  // that held focus UNDER this dialog on 2026-09-01.
  const first = entityPickerListEl.querySelector(".picker-item");
  if (first) first.focus();
  else if (!entityAddEl.hidden) entityAddNameEl.focus();
}

function threadCountLabel(n) {
  return n === 1 ? "1 thread" : n + " threads";
}

/// **THE PICKER'S COUNTS ARE THE RAIL'S COUNTS**, while it is open too. A conversation can be
/// created behind it (background work opens one, as RichBrief did on the 2026-12-14 guest), and
/// a count painted once at opening then disagrees with the rail beside it.
function paintEntityPickerCounts() {
  if (deferWhilePressed(entityPickerListEl, paintEntityPickerCounts)) return;
  if (entityPickerEl.hidden) return;
  for (const row of entityPickerListEl.querySelectorAll(".picker-item")) {
    const group = navTree.groups.find((g) => g.entity.id === row.dataset.company);
    const meta = row.querySelector(".picker-meta");
    if (group && meta) meta.textContent = threadCountLabel(companyRowCount(group));
  }
}

/// A chat or company opened by hand dismisses the thread question.
/// The separate first-run question about this copy of Rich stays open.
function closeAnsweredThreadQuestion() {
  if (!entityPickerEl.hidden && entityPickerAsksThread) closeEntityPicker();
}
function nothingChosen() {
  return handNavigations === 0 && mainView !== "entity" && !launchCreating;
}
window.addEventListener("richos:rail-page", (e) => {
  syncDraftSpare();
  if (e.detail !== "chats") {
    if (!entityPickerEl.hidden && entityPickerAsksThread) {
      closeEntityPicker();
      if (nothingChosen() && needsLaunchChat()) companyQuestionWaits = true;
    }
  } else if (companyQuestionWaits) {
    companyQuestionWaits = false;
    if (nothingChosen() && needsLaunchChat()) startNewThreadFlow();
  }
});

function closeEntityPicker() {
  endStartupChoices();
  const cancel = entityPickerCancel;
  entityPickerCancel = null;
  cancel?.();
  entityPickerEl.hidden = true;
  entityPickerResolve = null;
}

entityPickerEl.addEventListener("click", (e) => {
  if (e.target === entityPickerEl) closeEntityPicker();
});

/// **"Not now" on the first-run company question** (D5).
///
/// It closes the sheet and does NOTHING else, which is the whole point: `requireCompanyChoice`
/// called `showCompanyBlock()` before it opened this, so the composer is already switched off
/// with `#composer-choose-company` beside it. He lands on a surface that says what is missing
/// and carries the control that fixes it, instead of on an armed composer over a company he
/// never chose — the §21 leak this modal was guarding against, which is why deferring is safe
/// rather than a relaxation of that gate.
///
/// It does not remember the deferral. The question returns on the next launch because the
/// answer is still missing and he still cannot type without it; the note above the button
/// says so rather than letting him find out.
entityPickerLaterEl.addEventListener("click", () => {
  closeEntityPicker();
  inputEl.blur();
});
entityPickerListEl.addEventListener("keydown", (e) => {
  // A held key can follow Tab into the question. Require a fresh activation.
  if (e.repeat && (e.key === "Enter" || e.key === " ")) e.preventDefault();
  moveListFocus(e, ".picker-item");
});

// ---------------------------------------------------------------------------------------
// WHICH COMPANY THIS COPY OF RICH WORKS FOR (slice 4 — `entity_choice` / `choose_entity`)
//
// THE DEFECT THIS CLOSES, measured on 2026-09-01 against an installed bundle launched the
// way the CEO launches it: `open` hands the process to launchd with working directory `/`,
// `EntityRegistry::resolve_root("/")` correctly refuses to guess, and the first sentence
// typed into the window came back as "no active thread, and no entity was named — Rich
// will not guess which entity area this belongs to." Zero lines reached the ledger.
//
// The picker WAS already opening on that launch. It did not help, for a reason nothing but
// a real launch would have shown: `init()` ends with `inputEl.focus()`, which took focus
// straight back off the picker's first row, so the composer was focused UNDER an open
// dialog and every keystroke went into a box that could not send. Both halves are fixed
// here — the answer is now durable, and focus stays where the question is.
// ---------------------------------------------------------------------------------------

/// What the composer says while no company is known. Same register as every other blocked
/// line: what will not happen, why, and — because this one is HIS to fix — the control is
/// rendered directly beneath it rather than described.
const COMPANY_UNCHOSEN_BLOCK =
  "I don't know which company this work is for yet, so I won't file it anywhere. Pick one " +
  "and I'll take it from there.";

/// WHAT THE BOX ITSELF SAYS WHILE IT IS SWITCHED OFF — candidate-.2 defect #6.
///
/// The audit: *"With the company deferred, the composer is switched off but still reads 'Talk
/// to Rich…', shows no disabled styling, and silently discards every keystroke."* Measured on
/// the running page before this: `disabled false`, `opacity 1`, `cursor auto`, `placeholder
/// "Talk to Rich…"`, send enabled — and Enter did nothing, leaving the typed word sitting in a
/// box that would never take it.
///
/// `showUnboundView` had already written the rule down, three hundred lines above and for the
/// other blocked state: *"an inviting 'Talk to Rich…' above a dead field is the composer
/// telling a small lie about what it will do."* The company block simply never picked it up.
/// This is that same treatment, not a new idea.
///
/// ONE SENTENCE FOR ALL THREE COMPANY BLOCKS, and it is true in each: no company chosen yet,
/// no company known at all, and a company pinned from outside the window that cannot be made
/// sense of. In every one of them Rich does not know the company. It says nothing about who
/// fixes it or when — the line directly above the box says that, in the register each case
/// needs, and `aria-describedby` now attaches it to the box so a screen reader gets the why
/// with the control rather than near it.
const COMPANY_BLOCK_PLACEHOLDER = "Send is off until I know the company";

/// Switch the box off, or back on, and keep the placeholder honest either way. Split out
/// because three call sites need it and a fourth (the pinned branch) used to set only two of
/// the five things that make a composer look switched off.
function setComposerLive(live) {
  inputEl.disabled = !live;
  sendBtn.disabled = !live;
  idlePlaceholder = live ? "Talk to Rich…" : COMPANY_BLOCK_PLACEHOLDER;
  inputEl.placeholder = idlePlaceholder;
}

function showCompanyBlock() {
  const line = companyBlockLine();
  sendBlockedReason = line;
  composerBlockedEl.textContent = line;
  composerBlockedEl.hidden = false;
  chooseCompanyRowEl.hidden = false;
  setComposerLive(false);
}

function clearCompanyBlock() {
  if (sendBlockedReason === COMPANY_UNCHOSEN_BLOCK || sendBlockedReason === COMPANY_NONE_KNOWN_BLOCK) {
    sendBlockedReason = null;
    // ONLY WHEN THIS BLOCK IS THE ONE THAT LIFTED. The unbound-thread block switches the same
    // box off for a different reason and owns its own placeholder; re-arming the composer on
    // the way past would put "Talk to Rich…" back over a field that still cannot send.
    setComposerLive(true);
  }
  composerBlockedEl.hidden = true;
  chooseCompanyRowEl.hidden = true;
}

/// The boot path for a launch that resolved no company. Blocks send, renders the control,
/// and opens the picker on top — so the answer is one click away and dismissing the dialog
/// leaves a way back rather than a dead composer.
/// The same condition, when `RICHOS_ENTITY` was set outside the window. Nothing here can
/// change it, so the app does NOT open a picker whose every answer would be refused — it
/// says what happened and names who owns it (§21's rule for a state he cannot fix).
const COMPANY_PINNED_BLOCK =
  "This copy of me was told which company it works for when it was started up, from " +
  "outside this window and I can't make sense of what it was told, so I won't file " +
  "anything until whoever set RichOS up has sorted it out.";

/// What the composer says on a first launch, when there is no company to pick yet.
///
/// SEPARATE FROM `COMPANY_UNCHOSEN_BLOCK`, because "pick one" is not an instruction a person
/// with an empty list can follow. Before 2026-09-04 this state was unreachable — the picker
/// always had six companies in it, they belonged to the app's author, and for anybody else
/// they were all wrong answers.
const COMPANY_NONE_KNOWN_BLOCK =
  "I don't know about any of your companies yet, so I've nothing to file this under. Tell " +
  "me one and I'll take it from there.";

function requireCompanyChoice() {
  if (entityChoice && entityChoice.pinnedByEnvironment) {
    sendBlockedReason = COMPANY_PINNED_BLOCK;
    composerBlockedEl.textContent = COMPANY_PINNED_BLOCK;
    composerBlockedEl.hidden = false;
    chooseCompanyRowEl.hidden = true;
    setComposerLive(false);
    return;
  }
  showCompanyBlock();
  openEntityPicker(chooseCompany, { forCompany: true });
}

/// The composer's blocked line, in whichever of its two shapes is true right now.
function companyBlockLine() {
  const noneKnown = !!(entityChoice && Array.isArray(entityChoice.options) && entityChoice.options.length === 0);
  return noneKnown ? COMPANY_NONE_KNOWN_BLOCK : COMPANY_UNCHOSEN_BLOCK;
}

/// The CEO answers. Durable on the Rust side before anything else happens, so he is asked
/// exactly once.
async function chooseCompany(entityId) {
  let next;
  try {
    next = await Bridge.invoke("choose_entity", { entityId });
  } catch (e) {
    // Whatever the command refused with is written FOR HIM (an unregistered company, or
    // an install pinned from outside the app), so unlike `create_thread_in`'s machinery
    // errors it is shown as it stands.
    composerBlockedEl.textContent = String(e);
    composerBlockedEl.hidden = false;
    return;
  }
  entityChoice = next;
  clearCompanyBlock();
  refreshCompanySetting();
  await refreshNavigation();
  const activeId = next && next.active ? next.active.thread_id : null;
  if (activeId && threadRow(activeId)) await openThread(activeId);
  // `openThread` renders it when there was a thread to open. When there was not — which is
  // every launch that resolved no thread — this is the only call that reaches it, and a
  // company he just chose is exactly the company the notice is about.
  await renderFirstRunNotice();
  syncComposerMode();
  inputEl.focus();
  putAwaited();
  if (dictationFeatureOwed) await createDictationFeature();
}

/// HE ADDS ONE OF HIS OWN COMPANIES.
///
/// `register_entity` writes the file BEFORE it moves anything in memory, and — when nothing
/// has been chosen yet — makes the new company the one in force and opens a thread in it. So
/// the first company a first-run user adds takes him straight from a blocked composer to a
/// working conversation, with no relaunch, exactly as `chooseCompany` does for an existing
/// one. This function is the same sequence as that one from `entityChoice = next` on, and
/// that is on purpose: two paths to one state that refreshed different things would be two
/// states.
async function addCompany() {
  const displayName = entityAddNameEl.value.trim();
  const folder = entityAddFolderEl.value.trim();
  // Added from "+ New chat or company" (round 32): it arrives in the rail as its own section,
  // and a new chat in it is already open, because that is what he is about to do next.
  const fromMenu = formInMenu();
  entityAddErrorEl.hidden = true;
  entityAddGoEl.disabled = true;
  let next;
  try {
    next = await Bridge.invoke("register_entity", { displayName, folder: folder || null });
  } catch (e) {
    // Whatever the command refused with is written FOR HIM — a blank name, a folder that
    // isn't there, a folder shared with a company he already has — so it is shown as it
    // stands rather than replaced with a generic failure.
    entityAddErrorEl.textContent = String(e);
    entityAddErrorEl.hidden = false;
    entityAddGoEl.disabled = false;
    entityAddNameEl.focus();
    return;
  }
  entityAddGoEl.disabled = false;
  entityAddNameEl.value = "";
  entityAddFolderEl.value = "";
  entityChoice = next;
  closeEntityPicker();
  closeNewChatMenu();
  if (next && next.chosen) clearCompanyBlock();
  refreshCompanySetting();
  await refreshNavigation();
  // Rich can add a different company during this refresh. Use the ID returned by this add.
  const addedId = fromMenu ? next.addedEntityId : null;
  const activeId = next && next.active ? next.active.thread_id : null;
  if (addedId) {
    arrivedCompany = { id: addedId, at: Date.now() };
    startNewChatIn(addedId);
  } else if (activeId && threadRow(activeId)) await openThread(activeId);
  // The first company a first-run user adds is the one this notice exists for, and it is
  // added AFTER boot — so the boot-time read found no binding and said nothing.
  await renderFirstRunNotice();
  syncComposerMode();
  inputEl.focus();
  putAwaited();
  if (dictationFeatureOwed) await createDictationFeature();
}

entityAddGoEl.addEventListener("click", addCompany);
// A refusal answers the name he tried; the moment he types another, it no longer applies.
entityAddNameEl.addEventListener("input", () => {
  entityAddErrorEl.hidden = true;
});
// Enter in either field submits, because a two-field form whose only commit is a button is
// a form people press Enter in and nothing happens.
for (const field of [entityAddNameEl, entityAddFolderEl]) {
  field.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      addCompany();
    }
  });
}

/// ONE FOLDER PICKER FOR EVERY FIELD THAT TAKES A FOLDER (CEO feedback 2026-10-06, item 2c
/// and repositories2.mov; 2026-10-06_03: "In general, input fields like these should always
/// make it as easy as possible for the user to select the folder"). A click in the field
/// opens the system folder chooser (`pick_folder`, run by the shell from Rust); the folder he
/// chooses fills the field, and closing the chooser without one leaves it as it was. The
/// field stays a text field, so typing or pasting a path still works. Every folder field in
/// the app takes this, and only this, so they behave identically: the first-run company
/// sheet's below, and the connected-folders sheet's in `repositories.js`.
function attachFolderPicker(input, title, onPicked) {
  let picking = false;
  input.addEventListener("click", async () => {
    if (picking || input.disabled || input.readOnly) return;
    picking = true;
    try {
      const chosen = await Bridge.invoke("pick_folder", { title });
      if (typeof chosen === "string" && chosen) {
        input.value = chosen;
        input.dispatchEvent(new Event("input", { bubbles: true }));
        if (onPicked) onPicked(chosen);
      }
    } catch (error) {
      // The chooser could not open. The field still takes a typed path, so nothing is lost.
      console.warn("[richos] folder chooser:", error);
    } finally {
      picking = false;
    }
  });
}
window.RichFolderPicker = { attach: attachFolderPicker };
attachFolderPicker(entityAddFolderEl, "Choose the company's folder");

chooseCompanyBtnEl.addEventListener("click", () => openEntityPicker(chooseCompany, { forCompany: true }));

/// The same answer, as a durable SETTING — one state, two doors, the same arrangement
/// Techy Mode and the opening screen already use.
///
/// The door is the UNIVERSAL settings menu (§15: "that little settings button is ALWAYS
/// EVERYWHERE ON EVERY PAGE"), registered as a capability exactly as those two are, so
/// `settings-button.js` keeps its standalone contract and never learns what a Bridge is.
/// Why that menu and not the rail's preferences popover is measured and is written down in
/// `buildCompanyRow`.
///
/// It governs NEW conversations. A thread's company is immutable after creation (ECS §3.2),
/// so nothing here can move a conversation that already exists.
function registerCompanySetting() {
  if (!window.RichSettings || !window.RichSettings.registerCompany) return;
  window.RichSettings.registerCompany({
    read: () => entityChoice && { ...entityChoice, options: sortCompanies(entityChoice.options || []) },
    write: (id) => chooseCompany(id),
  });
}

function refreshCompanySetting() {
  if (window.RichSettings && window.RichSettings.refreshCompany) window.RichSettings.refreshCompany();
}

async function refreshEntityChoice() {
  entityChoice = await invokeQuiet("entity_choice");
  registerCompanySetting();
  return entityChoice;
}

// ---------------------------------------------------------------------------------------
// FIRST-RUN SETUP — OPTION D (`setup.rs`, `setup_view.rs`)
//
// THE LAUNCH BLOCKER THIS CLOSES, in the record's own words (`ceo-decisions.md` §19): "today
// RichOS runs on his Mac and would not run on anyone else's". A customer needs Claude Code
// AND the engine directory, and the engine "ships in no payload and has no route onto
// another machine at all". This is the sheet that offers to fix both.
//
// IT IS ASKED BEFORE THE MEMORY QUESTION AND BEFORE THE COMPANY QUESTION, and the order is
// not cosmetic: without a `claude` binary and an engine directory there is nothing for a
// corpus to be read BY and nothing for a company to be chosen FOR. One dialog at a time —
// answering this one asks the next, exactly as `closeMemorySetup` already asks the company
// question.
//
// NO TERMINAL, NO PATH, NO VERSION NUMBER. Every string on this sheet comes from the
// backend (`Component::display_name`, `Component::why`, `SETUP_ACCOUNT_NOTE`, and each
// `SetupError`'s own Display), and the tests on both sides assert what they must not
// contain. Nothing is composed here.
// ---------------------------------------------------------------------------------------

let setupState = null;
/// True while a press of "Set it up" runs. The video tools' background download (started at
/// launch, `setup_view::start_video_tools_download`) reports on the same channel, and while a
/// press runs its lines keep the progress line, so "Getting Claude Code…" is not overwritten by a
/// percentage of a download nobody is waiting for.
let setupRunning = false;
/// The background download's latest line while it runs, else null. A sheet that opens or finishes
/// meanwhile shows it at once rather than gaining a line a moment later under his cursor.
let videoToolsLine = null;
/// The background download's last state ("started", "done" or "failed") heard since the press
/// began, else null: its end can arrive before `run_setup`'s answer does.
let videoToolsHeard = null;
/// True while a finished press waits for the video tools: the heading carries their progress
/// line, and becomes "Setup is done." only when they are in (the CEO, 2026-10-07).
let setupDoneWaitsForVideoTools = false;

// ---------------------------------------------------------------------------------------
// ROUND 19'S SHEET, STATES 1 TO 3 (dictation plan revision 2, slice 4, section 2 rows 1-3),
// drawn only when the backend says dictation is there (`ask.dictation`, from
// `richos_core::dictation_ready`); with it off, every line below is skipped and the sheet is
// exactly as it was.
//
//   1  "There's a bit of setting up to do first." and one sentence per item, his name and
//      line for the voice and video tools among them, even while they download.
//   2  "Setting things up": Rich's line (his download line, only while BOTH speech models are
//      fetched, minor 10), then a row per item, Installed / Installing… / Waiting, the voice and
//      video tools' row counting the whole download ("490 MB of 1.06 GB") on a moving bar.
//   3  "You're all set.", Rich's "Voice is ready. You can just talk to me now instead of
//      typing.", and Start.
//
// THE ONE PLACE THE BUILD DIFFERS FROM THE DRAWING, by his 2026-10-07 instruction: the voice and
// video tools download in the background from launch and nothing waits for them, so Start is on
// the sheet as soon as Claude Code and the engine are in, while the voice row still counts.
// ---------------------------------------------------------------------------------------

/// The rows of state 2, one per item on the sheet, or null when the sheet is not in state 2 or 3.
/// Each is `{component, name, state}` with state "wait", "now" or "done".
let setupRows = null;
let stopSetupTour = null;
/// True once a finished press shows Start (state 3, or state 2 with the voice row counting).
let setupStartShown = false;
/// The voice and video tools download's last summed reading: `{received, of, counter, both}`.
let videoToolsCount = null;

const SETUP_R19_TITLE_ASK = "There's a bit of setting up to do first.";
const SETUP_R19_TITLE_RUN = "Setting things up";
const SETUP_R19_TITLE_DONE = "You're all set.";
const SETUP_R19_VOICE_READY = "Voice is ready. You can just talk to me now instead of typing.";

const capitalizedName = (s) => (s ? s.charAt(0).toUpperCase() + s.slice(1) : s);

function setupDictation() {
  return !!(setupState && setupState.ask && setupState.ask.dictation);
}

/// Every row in, the voice and video tools included: state 3.
function setupAllIn() {
  return !!setupRows && setupRows.every((r) => r.state === "done");
}

/// Rich's line: "Voice is ready." once everything is in and the press is done; his download line
/// while the voice row counts a download of both speech models; otherwise nothing.
function renderSetupRichLine() {
  const ask = setupState && setupState.ask;
  const voice = setupRows && setupRows.find((r) => r.component === "media-tools");
  let line = "";
  if (setupStartShown && setupAllIn()) line = SETUP_R19_VOICE_READY;
  else if (voice && voice.state === "now" && videoToolsCount && videoToolsCount.both && ask && ask.download_line)
    line = ask.download_line;
  setupRichTextEl.textContent = line;
  // The avatar is fetched the first time the line is drawn, never at boot (index.html says why).
  if (line && !setupRichAvatarEl.getAttribute("src")) setupRichAvatarEl.src = "assets/rich-hand.png";
  setupRichLineEl.hidden = !line;
}

/// The rows, from `setupRows` and the download's last reading.
///
/// **THE ROWS ARE UPDATED IN PLACE, NEVER REBUILT** (his recording of nightly 54,
/// `richos-hq/docs/ceo-input/2026-10-13_1/animations.mov`). This used to empty the list and draw
/// every row again, and it runs on every counter reading of the download, about five a second.
/// Each reading made a new spinner, whose rotation began again at 0 degrees: at 60 frames a
/// second his screen showed both spinners sweep from 12 o'clock to about 3 o'clock and snap back
/// every 12 frames (200 ms; 360 degrees per 0.9 s for 0.2 s is 80 degrees), never once going
/// round. Round 19 (`design/mockups/rounds/round-19/dictation.html`, `runSetup`) writes only the
/// counter and the bar's width while it counts, so its ring turns without a break; so do these.
function renderSetupSteps() {
  setupStepsEl.hidden = !setupRows;
  if (!setupRows) {
    setupStepsEl.replaceChildren();
    return;
  }
  // Built once per set of items; a different set (another press) is built afresh.
  const drawn = [...setupStepsEl.children].map((li) => li.dataset.component).join(",");
  if (drawn !== setupRows.map((r) => r.component).join(",")) {
    setupStepsEl.replaceChildren(...setupRows.map((row) => {
      const li = document.createElement("li");
      li.dataset.component = row.component;
      const mark = document.createElement("span");
      mark.className = "setup-step-mark";
      mark.setAttribute("aria-hidden", "true");
      const name = document.createElement("span");
      name.className = "setup-step-name";
      name.textContent = row.name;
      const state = document.createElement("span");
      state.className = "setup-step-state";
      li.append(mark, name, state);
      return li;
    }));
  }
  setupRows.forEach((row, i) => paintSetupStep(setupStepsEl.children[i], row));
  renderSetupRichLine();
  paintSetupSuite();
}

/// Six tools turn Ready when the engine is in. RichScribe and RichBrief wait for the voice
/// and video tools too. A row that is absent from the sheet is already installed.
function paintSetupSuite() {
  if (!setupRows || !window.RichSuiteTools) return;
  const engine = setupRows.filter((r) => r.component !== "media-tools").every((r) => r.state === "done");
  const voice = setupRows.filter((r) => r.component === "media-tools").every((r) => r.state === "done");
  window.RichSuiteTools.arrive(setupSuiteEl.firstElementChild, engine, voice);
}

/// Replace the strip as setup moves from the offer to installation.
function drawSetupSuite(r19, arriving) {
  endSetupTour();
  const suite = r19 && window.RichSuiteTools;
  setupPanelEl.classList.toggle("has-suite", !!suite);
  setupSuiteEl.replaceChildren(...(suite ? [window.RichSuiteTools.strip(arriving)] : []));
  setupSuiteEl.hidden = !suite;
}

function endSetupTour() {
  stopSetupTour?.();
  stopSetupTour = null;
}

/// One row, changed only where it differs from what is drawn.
function paintSetupStep(li, row) {
  const cls = "setup-step is-" + row.state;
  if (li.className !== cls) li.className = cls;
  const mark = li.querySelector(".setup-step-mark");
  const check = row.state === "done" ? "✓" : "";
  if (mark.textContent !== check) mark.textContent = check;
  const state = li.querySelector(".setup-step-state");
  const counting = row.component === "media-tools" && row.state === "now" && videoToolsCount && videoToolsCount.counter;
  let words;
  if (row.state === "done") words = "Installed";
  else if (counting) words = videoToolsCount.counter;
  // A STEP THAT FAILED STOPS SAYING IT IS INSTALLING (found on the guest, 2026-10-08: the
  // engine's download was refused and its row kept "Installing…" and a turning spinner under
  // the failure sentence). The row goes still with no word of its own; the failure's own
  // sentence, verbatim, is directly beneath the rows (`#setup-error`).
  else if (row.state === "failed") words = "";
  else words = row.state === "now" ? "Installing…" : "Waiting";
  if (state.textContent !== words) state.textContent = words;
  // The one element whose words carry digits and a decimal point (setup.js case 2's declared
  // exemption names it by this attribute).
  if (counting) state.dataset.counter = "";
  else delete state.dataset.counter;
  let bar = li.querySelector(".setup-step-bar");
  if (counting && videoToolsCount.of > 0) {
    if (!bar) {
      bar = document.createElement("span");
      bar.className = "setup-step-bar";
      bar.setAttribute("aria-hidden", "true");
      bar.append(document.createElement("b"));
      li.append(bar);
    }
    bar.firstChild.style.width = Math.min(100, (100 * videoToolsCount.received) / videoToolsCount.of).toFixed(1) + "%";
  } else if (bar) bar.remove();
  // EVERY SPINNER KEEPS ONE CLOCK. A spinner that starts (a row that begins installing, or the
  // voice row drawn again by `lockSetupHeight`'s measurement of the finished sheet the moment
  // Start appears) takes its angle from the document's clock rather than from 0 degrees, so it
  // never jumps, and two rows turning at once turn together.
  if (row.state === "now" && mark.getAnimations) {
    for (const a of mark.getAnimations()) if (a.startTime !== 0) a.startTime = 0;
  }
}

function setSetupRow(component, state) {
  const row = setupRows && setupRows.find((r) => r.component === component);
  if (row) row.state = state;
}

/// State 2 begins: the press. One row per item on the sheet; the voice and video tools' row is
/// counting already when their background download is running.
function beginSetupRows(ask) {
  const tools = setupState && setupState.status && setupState.status.media_tools;
  setupRows = ask.items.map((i) => ({
    component: i.component,
    name: capitalizedName(i.name),
    state: i.component === "media-tools"
      ? (videoToolsHeard === "done" || (tools && tools.present) ? "done" : (videoToolsLine || setupState.downloading ? "now" : "wait"))
      : "wait",
  }));
  setupStartShown = false;
  setupTitleEl.textContent = SETUP_R19_TITLE_RUN;
  setupItemsEl.hidden = true;
  setupNoteEl.hidden = true;
  setupProgressEl.hidden = true;
  drawSetupSuite(true, true);
  renderSetupSteps();
}

/// **START DOES NOT MOVE UNDER HIS HAND** (case 17's rule, for round 19's Start). When the
/// download finishes, the sheet goes from his three-line download line and a counting row with a
/// bar to "Voice is ready." and Installed, and a centered panel that shrank by that much moved
/// Start up 81 px, measured (setup.js case 25). So the moment Start appears, the panel is held at
/// the taller of the sheet as it is now and the finished sheet (drawn and measured in the same
/// task, so no frame of it is painted), and Start sits at the panel's foot.
function lockSetupHeight() {
  // Measured in the held layout itself, so its margins are the ones being measured.
  setupPanelEl.style.minHeight = "";
  setupPanelEl.classList.add("is-held");
  const now = setupPanelEl.getBoundingClientRect().height;
  const states = (setupRows || []).map((r) => r.state);
  const title = setupTitleEl.textContent;
  (setupRows || []).forEach((r) => { r.state = "done"; });
  setupTitleEl.textContent = SETUP_R19_TITLE_DONE;
  renderSetupSteps();
  const done = setupPanelEl.getBoundingClientRect().height;
  (setupRows || []).forEach((r, i) => { r.state = states[i]; });
  setupTitleEl.textContent = title;
  renderSetupSteps();
  setupPanelEl.style.minHeight = Math.ceil(Math.max(now, done)) + "px";
}

function releaseSetupHeight() {
  setupPanelEl.style.minHeight = "";
  setupPanelEl.classList.remove("is-held");
}

/// The heading of a finished press: "You're all set." once the voice and video tools are in too,
/// "Setting things up" while they still count, and the existing failure heading if they failed.
function paintSetupR19Outcome() {
  if (videoToolsHeard === "failed") {
    setupTitleEl.textContent = "I couldn't finish the setup.";
  } else {
    setupTitleEl.textContent = setupAllIn() ? SETUP_R19_TITLE_DONE : SETUP_R19_TITLE_RUN;
  }
  renderSetupSteps();
}

let providerAuth = null;
let providerPoll = null;
const providerConnectEl = el("provider-connect");
const providerCancelEl = el("provider-cancel");

function renderProviderAuth(view) {
  providerAuth = view;
  if (!view) return;
  setupAccountEl.textContent = view.message;
  setupAccountEl.hidden = false;
  const connecting = view.state === "connecting";
  const canConnect = !["connected", "unavailable"].includes(view.state);
  providerConnectEl.hidden = !canConnect || connecting;
  providerConnectEl.disabled = false;
  providerCancelEl.hidden = !connecting;
  // Round 19's finished sheet has Start where the sheet had Close; sign-in holds either.
  if (setupStartShown) setupStartEl.hidden = connecting;
  else setupCloseEl.hidden = connecting;
  if (providerPoll) { clearTimeout(providerPoll); providerPoll = null; }
  if (connecting) providerPoll = setTimeout(async () => {
    try { renderProviderAuth(await Bridge.invoke("provider_auth_poll")); }
    catch (_) { renderProviderAuth({state: "failed", message: "Account connection could not be verified. Try again."}); }
  }, 750);
}

async function openAccountConnection() {
  if (!setupState) await refreshSetup();
  if (setupState?.ask?.items?.length) {
    openSetupSheet(setupState.ask, {canInstall: setupState.ask.can_install});
    return;
  }
  openSetupSheet({items: [], account_note: "Checking your account connection."}, {canInstall: false});
  setupTitleEl.textContent = "Your Anthropic account";
  renderProviderAuth(await invokeQuiet("provider_auth_status"));
}

providerConnectEl.addEventListener("click", async () => {
  providerConnectEl.disabled = true;
  try { renderProviderAuth(await Bridge.invoke("provider_auth_start")); }
  catch (_) { renderProviderAuth({state: "failed", message: "Sign-in could not start. Try again."}); }
});
providerCancelEl.addEventListener("click", async () => {
  providerCancelEl.disabled = true;
  try { renderProviderAuth(await Bridge.invoke("provider_auth_cancel")); }
  catch (_) { renderProviderAuth({state: "connecting", message: "Sign-in could not be canceled. Try again."}); }
  finally { providerCancelEl.disabled = false; }
});
window.RichSettings.registerAccount({open: openAccountConnection});
/// Set when the setup sheet opened ahead of the memory question, so that question is asked
/// the moment this one closes rather than being stacked on top of it.
let memoryQuestionDeferred = false;

async function refreshSetup() {
  setupState = await invokeQuiet("setup_status");
  paintScribeTools();
  if (setupState?.status?.claude?.present) providerAuth = await invokeQuiet("provider_auth_status");
  return setupState;
}

/// ROUND 70: RichScribe's item in the rail waits for the voice & video tools it runs on, and
/// arrives when they are in (`nav-rail.js` `setScribeTools`). Withheld only while setup's own
/// answer says they are missing and their download has not said done.
function paintScribeTools() {
  const tools = setupState && setupState.status && setupState.status.media_tools;
  const missing = !!(tools && tools.present === false) && videoToolsHeard !== "done";
  if (window.RichNavRail && window.RichNavRail.setScribeTools) window.RichNavRail.setScribeTools(!missing);
}

/// Ask, or explain, or say nothing at all. Returns true when the sheet opened, so `init` can
/// hold the memory question back instead of stacking a second dialog on this one.
function maybeAskAboutSetup() {
  if (startupWaitsForHome || !setupState || !setupState.ask) return false;
  const { ask } = setupState;
  if (!ask.items.length) {
    if (providerAuth && providerAuth.state !== "connected") {
      openAccountConnection();
      return true;
    }
    return false;
  }
  openSetupSheet(ask, { canInstall: ask.can_install });
  return true;
}

/// His account sentence (CEO, 2026-10-08) ends in a call to action that is a link: the words
/// below, underlined, open the Claude pricing page in his browser. `claude.com/pricing` is a KEY
/// into the allowlist in `src-tauri/src/opener.rs`, not a URL the shell acts on. The `title` is
/// the same key, so the destination is visible on hover.
const SETUP_ACCOUNT_LINK_TEXT = "sign up there first and pick the Ultra tier";
const SETUP_ACCOUNT_LINK_KEY = "claude.com/pricing";
function renderSetupAccountNote(note) {
  const at = note.indexOf(SETUP_ACCOUNT_LINK_TEXT);
  if (at < 0) { setupAccountEl.textContent = note; return; }
  const a = document.createElement("a");
  // A real `href` keeps it a link (underline, focusable, announced). No scheme is written
  // here: the web layer carries no network address, so the destination is disclosed in the
  // `title` as the key, and the click goes to the opener by that key.
  a.href = "#";
  a.title = SETUP_ACCOUNT_LINK_KEY;
  a.textContent = SETUP_ACCOUNT_LINK_TEXT;
  a.addEventListener("click", (event) => {
    event.preventDefault();
    Bridge.invoke("open_external", {target: SETUP_ACCOUNT_LINK_KEY}).catch(() => {});
  });
  setupAccountEl.replaceChildren(
    note.slice(0, at), a, note.slice(at + SETUP_ACCOUNT_LINK_TEXT.length));
}

function openSetupSheet(ask, opts) {
  setupDoneWaitsForVideoTools = false;
  providerConnectEl.hidden = true;
  providerCancelEl.hidden = true;
  // ROUND 19 (state 1) once dictation is there; the sheet as it was otherwise.
  const r19 = !!ask.dictation;
  setupPanelEl.classList.toggle("overlay-panel--setup", r19);
  setupItemsEl.classList.toggle("setup-items--r19", r19);
  setupItemsEl.hidden = false;
  setupRows = null;
  setupStartShown = false;
  setupStartEl.hidden = true;
  releaseSetupHeight();
  renderSetupSteps();
  drawSetupSuite(r19 && ask.items.length > 0, false);
  setupRichLineEl.hidden = true;
  // THE TITLE COUNTS WHAT IS MISSING, in words, because "1 item" is a package manager's
  // sentence and this is a conversation.
  const several = ask.items.length > 1;
  setupTitleEl.textContent = r19
    ? SETUP_R19_TITLE_ASK
    : several
      ? "There are a couple of things I need on this Mac."
      : "There's one thing I need on this Mac.";
  // AND THE SENTENCE UNDER IT COUNTS THE SAME WAY. It said "I can get them myself" under
  // both titles, so a machine missing only the engine read "There's one thing I need on this
  // Mac. I can get them myself" — the first screen a customer ever sees, disagreeing with
  // itself in the second sentence (ray-opus-a1, finding 7, 2026-09-04). Round 19 draws no
  // such sentence: its title says it.
  setupNoteEl.textContent = opts.canInstall && !r19
    ? several
      ? "I can get them myself. You just have to say so."
      : "I can get it myself. You just have to say so."
    : "";
  setupNoteEl.hidden = !setupNoteEl.textContent;

  setupItemsEl.replaceChildren();
  for (const item of ask.items) {
    const li = document.createElement("li");
    const name = document.createElement("span");
    name.className = "setup-item-name";
    const why = document.createElement("span");
    why.className = "setup-item-why";
    if (r19) {
      // ONE SENTENCE PER ITEM, as round 19 draws them: "My voice and video tools: the tools
      // I use…". For the video tools that is his sentence, word for word (setup.rs
      // MEDIA_TOOLS_NAME and MEDIA_TOOLS_WHY).
      name.textContent = capitalizedName(item.name) + ":";
      const text = document.createElement("span");
      text.append(name, " ", why);
      why.textContent = item.why;
      li.append(text);
    } else {
      name.textContent = item.name;
      why.textContent = item.why;
      li.append(name, why);
    }
    li.dataset.component = item.component;
    setupItemsEl.append(li);
  }

  // THE BYO-ANTHROPIC SENTENCE, above the button and not after it. Row 3.14's second
  // condition: D removes one setup step of two, and must not be sold as zero-touch.
  renderSetupAccountNote(ask.account_note || "");
  setupAccountEl.hidden = !setupAccountEl.textContent;

  // A BUILD THAT CANNOT INSTALL SAYS SO INSTEAD OF OFFERING A BUTTON THAT WILL FAIL. The
  // backend's own sentence, verbatim — it names the party who can fix it, which he cannot.
  setupErrorEl.textContent = opts.canInstall ? "" : ask.cannot_install_reason || "";
  setupErrorEl.hidden = !setupErrorEl.textContent;
  // Round 19 says how far the video tools are in the voice row, once he presses.
  setupProgressEl.hidden = r19 || !videoToolsLine;
  setupProgressEl.textContent = r19 ? "" : videoToolsLine || "";

  setupGoEl.hidden = !opts.canInstall;
  setupGoEl.disabled = false;
  setupLaterEl.hidden = !opts.canInstall;
  setupCloseEl.hidden = opts.canInstall;
  setupSheetEl.hidden = false;
  (opts.canInstall ? setupGoEl : setupCloseEl).focus();
  if (!setupSuiteEl.hidden) {
    // In a window shorter than the sheet, the sheet compacts instead of scrolling.
    window.RichSuiteTools.fit(setupPanelEl);
    stopSetupTour = window.RichSuiteTools.tour(setupSuiteEl.firstElementChild);
  }
}

function closeSetupSheet() {
  if (providerAuth?.state === "connecting") return;
  if (providerPoll) { clearTimeout(providerPoll); providerPoll = null; }
  setupDoneWaitsForVideoTools = false;
  setupRows = null;
  setupStartShown = false;
  releaseSetupHeight();
  if (setupSheetEl.contains(el("rich-profile"))) window.RichProfile.close({ instant: true, keepFocus: true });
  setupSheetEl.hidden = true;
  endSetupTour();
  // The question that was held back, asked now rather than never — the same handoff
  // `closeMemorySetup` performs for the company question. Without this line a fresh install
  // would answer setup and silently drop both of the others.
  if (memoryQuestionDeferred) {
    memoryQuestionDeferred = false;
    const memoryAsked = maybeAskAboutMemory();
    if (!memoryAsked && companyQuestionDeferred) {
      companyQuestionDeferred = false;
      requireCompanyChoice();
    }
  } else {
    inputEl.focus();
  }
}

/// **HE PRESSES "Set it up".** The button is disabled for the whole run — a second press
/// while Anthropic's installer is running would start a second installer.
async function runSetup() {
  setupGoEl.disabled = true;
  setupLaterEl.hidden = true;
  setupErrorEl.hidden = true;
  setupErrorEl.textContent = "";
  const r19 = setupDictation();
  if (r19) {
    // ROUND 19, STATE 2: the rows say what is happening, so there is no progress line, and no
    // button until there is a next step (round 19 draws none; seen on the guest, 2026-10-08, as a
    // disabled "Set it up" under the counting rows). A failure brings back Try again.
    beginSetupRows(setupState.ask);
    setupGoEl.hidden = true;
  } else {
    setupProgressEl.hidden = false;
    setupProgressEl.textContent = "Starting.";
  }
  let next;
  videoToolsHeard = null;
  setupRunning = true;
  try {
    next = await Bridge.invoke("run_setup");
  } catch (e) {
    setupRunning = false;
    // THE BACKEND'S SENTENCE, AS IT STANDS. Each `SetupError`'s Display says what happened
    // and whether his Mac was changed; rewriting it here would lose the instruction.
    setupProgressEl.hidden = true;
    // Round 19: the step that was installing stopped there.
    if (setupRows) {
      for (const row of setupRows) if (row.state === "now" && row.component !== "media-tools") row.state = "failed";
      renderSetupSteps();
    }
    setupErrorEl.textContent = String(e);
    setupErrorEl.hidden = false;
    setupGoEl.hidden = false;
    setupGoEl.disabled = false;
    setupGoEl.textContent = "Try again";
    setupLaterEl.hidden = false;
    return;
  }
  setupRunning = false;
  setupState = next;
  paintScribeTools();
  // THE ENGINE BRINGS THE DECODER (`whisper-cli` is in its runtime), so voice is asked again now:
  // with the models already downloaded in the background, voice switches on without a relaunch.
  refreshVoiceReadiness();
  // AND THE NEW VERSION'S RICH AND STU INSTRUCTIONS (CEO, 2026-10-22). The window asked when it
  // opened, which on an upgrade can be before this setup put the new engine in place; asked
  // again now, a changed rich.md/stu.md gets its question on this first start, not the next one
  // (second review rv-20261022T112835Z-4fb29728-8541, finding 1).
  if (next && next.complete && window.RichInstructionsUpdate) window.RichInstructionsUpdate.ask();
  // -------------------------------------------------------------------------------------
  // THE ACCOUNT ANSWER IS IN HAND BEFORE ANYTHING MOVES — audit-9 row 4.
  //
  // Ray, on candidate .9: the sheet "re-rendered under my cursor. It went from 'setting up
  // done / the software is installed' to 'setting up done / Your Anthropic account is
  // connected', and the `Close` button moved up ~46 px between the two. My click aimed at
  // Close landed on nothing and I had to click again." It is the very first button he presses.
  //
  // THE MECHANISM, and it is entirely this line's ordering. `provider_auth_status` was awaited
  // AFTER the done state had been painted, so the panel reached the screen with `Close` under
  // his cursor and with `#provider-connect` still above it — the
  // state `openSetupSheet` left them in. The answer then came back `connected`,
  // `renderProviderAuth` hid both of those controls, and the panel shrank by exactly their
  // height with his hand already on the way down.
  //
  // So the round trip happens FIRST and the sheet reaches its final size in ONE paint.
  // `setupProgressEl` stays up across it rather than being cleared first: the progress line is
  // the honest thing to show while a question is still being asked, and blanking it would put
  // an empty panel on screen for the length of the round trip.
  //
  // It also collapses what Ray counted as two sheets into the one it always was — the account
  // sentence is `#setup-account`, a paragraph INSIDE this sheet, not a second dialog. What made
  // it read as a second dialog was this re-render.
  // -------------------------------------------------------------------------------------
  const providerView = next && next.complete ? await invokeQuiet("provider_auth_status") : null;
  if (r19 && next && next.complete) {
    // ROUND 19, STATE 3, or state 2 with Start: Claude Code and the engine are in, so Start is
    // on the sheet now, whether or not the voice row is still counting (his 2026-10-07 words:
    // nothing in setup waits for the video tools). The heading becomes "You're all set." when
    // they are in too, here or in the listener below. The account rows stay where they are,
    // between the steps and Start.
    for (const row of setupRows || []) {
      if (row.component !== "media-tools") row.state = "done";
      else if (next.status?.media_tools?.present !== false || videoToolsHeard === "done") row.state = "done";
    }
    setupStartShown = true;
    setupGoEl.hidden = true;
    setupLaterEl.hidden = true;
    setupCloseEl.hidden = true;
    setupStartEl.hidden = false;
    paintSetupR19Outcome();
    setupAccountEl.hidden = false;
    if (providerView) renderProviderAuth(providerView);
    lockSetupHeight();
    if (!setupStartEl.hidden) setupStartEl.focus();
    return;
  }
  const lastLine = setupProgressEl.textContent;
  // The video tools still arriving keep their line, so it does not appear later under his cursor.
  setupProgressEl.hidden = !videoToolsLine;
  setupProgressEl.textContent = videoToolsLine || "";
  setupGoEl.hidden = true;
  setupLaterEl.hidden = true;
  setupCloseEl.hidden = false;
  setupNoteEl.hidden = false;
  // `complete` is the BACKEND'S answer, re-read from disk after the run rather than inferred
  // from "no step threw". A run whose steps all returned Ok and whose disk still says
  // something is missing must not say "I'm ready".
  // THE HEADING MOVES WITH THE STATE. It kept counting what was missing after the run
  // finished, so a successful install showed "There's one thing I need on this Mac." over
  // "That's everything. I'm ready." — two sentences contradicting each other on screen at the
  // same time (ray-opus-a1, finding 7, 2026-09-04). It is set from the same `next.complete`
  // the note is, so the two cannot come apart again.
  // AMERICAN ENGLISH (§13), and this is the one place in the sheet that was not.
  // "That's the setting up done" and "finish the setting up" are British idiom — the noun in
  // American English is "setup", and the product's own audience is non-technical CEOs in the
  // US. Ray's candidate .11 walk listed it at 17. The heading is the CEO's first sentence
  // after an install that takes minutes, so it is not a place to sound like somebody else.
  //
  // NOT "Setup is done." WHILE THE VIDEO TOOLS ARE STILL ARRIVING (the CEO, 2026-10-07: they
  // download "right away and independently of the other stuff"). `complete` is true with them
  // missing exactly while their background download runs (`setup_view::sheet_needs`), and a
  // press that found them alone on the sheet gets its answer before the download's first line
  // reaches the window. So the backend's `media_tools.present` decides, not whether a line has
  // been heard yet: the heading carries their progress line, and the listener below turns it
  // into "Setup is done." on their done line. One heading line either way, so `Close` stays put.
  const complete = !!(next && next.complete);
  setupDoneWaitsForVideoTools = complete && next.status?.media_tools?.present === false
    && videoToolsHeard !== "done" && videoToolsHeard !== "failed";
  paintSetupOutcome(complete && videoToolsHeard !== "failed");
  if (setupDoneWaitsForVideoTools) {
    setupTitleEl.textContent = videoToolsLine || lastLine;
    setupProgressEl.hidden = true;
  }
  setupItemsEl.replaceChildren();
  setupAccountEl.hidden = false;
  // Synchronous now: the answer was fetched above, so this is the same paint as everything
  // else in the done state rather than a second one a moment later.
  if (providerView) renderProviderAuth(providerView);
  setupCloseEl.focus();
}

/// The finished sheet's heading and note, from the backend's answer.
function paintSetupOutcome(complete) {
  setupTitleEl.textContent = complete
    ? "Setup is done."
    : "I couldn't finish the setup.";
  setupNoteEl.textContent = complete
    ? "The software is installed."
    : "That's everything I could do. Something is still missing. That part is for whoever set RichOS up to look at.";
}

setupGoEl.addEventListener("click", runSetup);
setupLaterEl.addEventListener("click", closeSetupSheet);
setupCloseEl.addEventListener("click", closeSetupSheet);
// START (round 19, state 3): the sheet's way out once Claude Code and the engine are in. It
// closes the sheet exactly as Close did. The first screen after it makes one offer, the welcome
// card (round 70); the tools come when Rich reads up, or after Not now (`maybeOfferTools`).
setupStartEl.addEventListener("click", closeSetupSheet);
// THE BACKDROP DOES NOT DISMISS THIS ONE, and it is the only overlay in the window that
// refuses to. Every other sheet here closes on a click outside it, which is the right
// default for a search box or a picker: nothing is lost by closing one.
//
// THE DEFECT THIS CLOSES (ray-opus-a2, published v1.0.1, 2026-09-04). This handler read
// `if (e.target === setupSheetEl) closeSetupSheet()`, and `#setup-sheet` IS the full-screen
// backdrop — the panel inside it is `.overlay-panel`. So every pixel around a compact
// centered panel dismissed the ONE step that puts an engine on the machine, and
// `closeSetupSheet` then handed straight off to the memory question. Measured under WebKit
// on both `missing-engine` and `missing-both`: sheet hidden=true, `run_setup` called=false,
// memory question showing=true. The app then looked set up and was not, and every send was
// refused for the rest of that install.
//
// A click that misses "Set it up" by sixty pixels is not consent to skip it. Neither is a
// click aimed at getting a window out of the way — a stranger dismisses dialogs by clicking
// beside them, and this is the first thing he ever sees. There is always a NAMED way out:
// "Not now" when there is something to install, "Close" when there is not, "Close" again
// once the run has finished. The only moment neither is on screen is during the install
// itself, and dismissing mid-download is precisely what must not happen either.
//
// ESCAPE IS NOT A MIS-AIMED CLICK, AND SINCE 2026-09-17 IT IS NOT INERT HERE EITHER. The CEO
// ruled that "the user must always be able to close any popup of any kind by simply tapping
// the escape key", and this sheet is a popup. What keeps the paragraph above true is the FORM
// of the declaration rather than an exception to his rule: `data-dismiss` on the element names
// "Not now", "Close" and round 19's "Start", so Escape presses whichever of them is on screen
// and does NOTHING when none is. That is the named way out, reached by the keyboard — never a second,
// quieter way out that the buttons do not have. During the install itself both buttons are
// hidden, so Escape is inert exactly then, which is the moment the defect above was about.
// `setup.js` case 14 holds all of it: the backdrop, the panel body, Escape mid-install, and
// Escape's equivalence to the button the rest of the time.
// (No backdrop listener at all. An empty one is a handler a later reader deletes as dead
// code; the absence, with this note above it, is the invariant.)

// LIVE PROGRESS. Anthropic's installer downloads the `claude` binary — 197,220,928 B on a
// Mac with no `zstd`, which macOS 15.6 does not ship (§19 finding 3) — so a sheet that said
// nothing until it finished would look hung for minutes.
Bridge.listen("richos://setup", (payload) => {
  const p = payload && payload.payload ? payload.payload : payload;
  if (!p) return;
  // AN ENGINE CAME INTO USE WITHOUT A PRESS (the app's own install after an update,
  // `setup_view::tell_the_window_the_engine_changed`): voice is asked again, so Talk to Rich
  // works without a relaunch. Nothing on the sheet moves; it never asked for this engine.
  if (p.component === "engine" && p.state === "updated") {
    refreshVoiceReadiness();
    return;
  }
  // THE VIDEO TOOLS' BACKGROUND DOWNLOAD (CEO, 2026-10-07: they "begin downloading in the
  // background at first launch, while the user does the rest of setup"). Its lines are this
  // step's own; while a press runs, that press keeps the line. When they are in, voice is asked
  // again so it switches on without a relaunch.
  if (p.component === "media-tools") {
    videoToolsLine = p.state === "started" ? p.what : null;
    videoToolsHeard = p.state;
    if (p.state === "done") paintScribeTools();
    if (p.state === "started" && typeof p.received === "number" && typeof p.of === "number") {
      videoToolsCount = { received: p.received, of: p.of, counter: p.counter || "", both: !!p.both_models };
    } else if (p.state !== "started") {
      videoToolsCount = null;
    }
    if (p.state === "done") refreshVoiceReadiness();
    // ROUND 19: the voice row counts, and turns Installed; the heading follows once Start is up.
    if (setupRows) {
      setSetupRow("media-tools", p.state === "done" ? "done" : p.state === "started" ? "now" : "failed");
      if (setupStartShown) paintSetupR19Outcome();
      else renderSetupSteps();
      if (p.state === "failed") {
        setupErrorEl.textContent = p.detail || p.what;
        setupErrorEl.hidden = false;
      }
      return;
    }
    // Round 19's first state draws no progress line.
    if (setupDictation() && !setupSheetEl.hidden && p.state !== "failed") return;
    if (setupRunning && p.state !== "failed") return;
    // A finished press waiting for them: the heading moves with their line, and says
    // "Setup is done." only once they are installed.
    if (setupDoneWaitsForVideoTools) {
      if (p.state === "started") {
        setupTitleEl.textContent = p.what;
        return;
      }
      setupDoneWaitsForVideoTools = false;
      paintSetupOutcome(p.state === "done");
      if (p.state === "done") return;
    }
  }
  if (p.state === "failed") {
    if (setupRows && p.component) {
      setSetupRow(p.component, "failed");
      renderSetupSteps();
    }
    setupProgressEl.hidden = true;
    setupErrorEl.textContent = p.detail || p.what;
    setupErrorEl.hidden = false;
    return;
  }
  // ROUND 19: a press's own steps move their rows; the rows are the progress.
  if (setupRows) {
    if (p.component && (p.state === "started" || p.state === "done")) {
      setSetupRow(p.component, p.state === "done" ? "done" : "now");
      renderSetupSteps();
    }
    return;
  }
  setupProgressEl.hidden = false;
  setupProgressEl.textContent = p.what;
});

// ---------------------------------------------------------------------------------------
// FIRST-RUN MEMORY SETUP (`provision.rs`, `memory.rs`)
//
// THE DEFECT THIS CLOSES: the installed, signed RichOS reaches the CEO's memory only
// because an engineer typed a symlink by hand on 2026-09-01 and wrote it down as a gap
// rather than a feature. Delete it and the boot log says "no corpus configured" on four
// lines — measured, pointer removed and restored, in
// `docs/verification/first-run-provisioning-2026-09-01/`. Nothing in the product created
// it, and nothing offered to. This is the offer.
//
// HIS PART IS ONE CLICK, AND HE IS SHOWN NO PATH. The location comes from the backend
// (`memory_status.offered_location`) rather than being composed here, so there is no second
// opinion about where his record goes. It is no longer put on the question, and a yes closes
// the sheet with no second box to dismiss (product hunt 2026-10-15, finding 15: a raw path
// ending in "RichOS/corpus", then a "That's set up" box that had to be closed).
// ---------------------------------------------------------------------------------------

let memoryState = null;
/// Set when the memory question opened ahead of the company question, so the company
/// question is asked the moment this one is answered rather than being stacked on top of
/// it. Two modal dialogs at once is not a calm instrument.
let companyQuestionDeferred = false;

const MEMORY_ASK =
  "I'll keep your decisions, your companies and how you work in a folder on this Mac and " +
  "nothing in it leaves this Mac. If this looks right, I'll set it up now.";
const MEMORY_DONE =
  "That's set up. From now on I'll keep what you tell me in that folder and read it back " +
  "when it matters.";
/// ONE string for two moments — the boot that finds a corpus it cannot read, and the setup
/// that finishes without the reader.
///
/// IT NAMES NO PARTY, AND THAT IS THE FIX. Until 2026-09-04 it said *"It needs whoever set
/// RichOS up to add it"*, which is the standard §21 shape for a state the CEO cannot clear —
/// and it was written on this machine, where somebody else did set RichOS up. On a customer's
/// Mac that person IS the reader: Andreas installs RichOS in his lunch break, accepts the
/// memory folder, and the product's headline promise dead-ends on an instruction to fetch a
/// third party who does not exist. Pointing a man at himself is worse than saying nothing.
///
/// WHY NOTHING IS OFFERED INSTEAD. The missing piece is the loro compiler — `loro-context.mjs`
/// and `loro-write.mjs`, the read half and the write half. The setup sheet two screens earlier
/// installs Claude Code and the engine because both have a route onto another machine; this
/// one has none. `git ls-files` in the public product repo returns zero `loro/` files, the
/// signed bundle's `Contents/Resources` holds `icon.icns` and nothing else, and the engine
/// release asset is built from `engine/`, which contains no compiler either. The bytes exist
/// only in the private `richos-hq` checkout. Publishing them is a decision about what ships
/// publicly, and it belongs to the CEO — not to a sentence in the window.
///
/// SO THE SENTENCE TELLS HIM THREE THINGS, in his own frame: what does not work (this folder
/// is not read or written), what still does (everything else — the conversations RichOS keeps
/// in its own store, which is where the thread history, the ledger and the journal live and is
/// untouched by any of this), and what he can do (nothing, and nothing is required of him).
/// The last clause is a statement about the app's behavior and not a promise about a date:
/// `resolve_tools` searches the install directory and the bundle's resources at every launch,
/// so a compiler that appears is picked up with no action from him.
const MEMORY_NO_READER =
  "Your memory folder is on this Mac and I can't read or write it yet: the part of me that " +
  "does isn't in this version. Nothing else is affected: our conversations stay on this Mac " +
  "and I pick them up when you come back. There's nothing for you to install and nothing for " +
  "you to fix. I'll start using the folder on my own as soon as that part arrives.";

async function refreshMemory() {
  memoryState = await invokeQuiet("memory_status");
  return memoryState;
}

/// WHAT DID NOT LOAD, AND WHY — the read half of `Ledger::history_health`.
///
/// A record written by a NEWER RichOS is one an older build cannot name, and the three
/// published builds (v1.0.0-v1.0.2) are still downloadable with no rollback in the
/// updater. The reader survives such a record now instead of failing the whole history on
/// it, and this is the half that makes surviving it honest: the app says how many records
/// it could not read and why, in the CEO's own words, at the top of the conversation the
/// statement is about.
///
/// EVERY STRING RENDERED HERE IS COMPOSED IN RUST (`Ledger::history_health`). Nothing is
/// assembled from a count on this side, for the same reason `machinery_view.rs` owns its
/// four sentences: "I could not read some of this" and "there was nothing to read" are
/// different statements and a renderer must never be in a position to substitute one for
/// the other.
///
/// `skipped === 0` hides it entirely. There is no reassuring "history loaded cleanly"
/// state and there should not be — a green tick over a check that found nothing to say is
/// the failure mode this whole change exists to avoid, not a smaller version of success.
async function renderHistoryNotice() {
  const box = el("history-notice");
  if (!box) return;
  const health = await invokeQuiet("history_health");
  if (!health || !health.skipped) {
    box.hidden = true;
    return;
  }
  el("history-notice-headline").textContent = health.headline;
  el("history-notice-detail").textContent = health.detail;
  box.hidden = false;
}

// ---------------------------------------------------------------------------------------
// THE FIRST-RUN NOTICE — the visible half of the onboarding offer
// (`onboarding.rs`, `main.rs::onboarding_view`, `docs/plans/richos-first-run-notice-2026-09-06.md`)
//
// THE GAP THIS CLOSES, in the words of the engineer who left it: "The first-run sheet is not
// built. Rich makes the offer in conversation; a CEO who does not read the first reply never
// sees it." Measured (`docs/verification/onboarding-honesty-2026-09-06/`, cell D1), the offer
// arrives inside a REPLY — so it requires him to type something first, and to read what comes
// back. A person who opens RichOS and looks at the screen is told nothing, and what he is
// looking at is an empty conversation.
//
// WHY IT IS NOT A FOURTH FIRST-RUN DIALOG. The design call and its reasoning are in the plan
// above; the short version is that a modal has only two exits, and the third exit — "leave it
// there, I will decide later" — is the honest answer at the one moment he has seen nothing.
//
// IT NEVER CONTRADICTS RICH, because it is not a second opinion. Both this and the priming
// block are derived from `Spine::onboarding_state`, which is derived from the two facts on
// disk. And the two controls each move that state BEFORE Rich's first turn: Start sends the
// acceptance as an ordinary message, so his first turn is the yes; "Not now" records the
// declination, so the next prime carries `DECLINED_BLOCK` and he is not offered again.
// ---------------------------------------------------------------------------------------

/// What is on screen right now, so a press can be answered without asking the backend twice.
/// `null` until the first read. This is NOT a record of whether the notice was shown — it does
/// not survive the launch, nothing reads it to decide anything, and `onboarding.rs`'s module
/// doc bans the durable version of that idea by name.
let firstRunState = null;
let firstRunRead = 0;
let firstRunViewContext = null;
const firstRunActions = new Map();
function firstRunContext() {
  return JSON.stringify([activeThreadId, activeContext && activeContext.entity_id, draftEntityId, mainView]);
}
function firstRunButtons(disabled) {
  el("first-run-start").disabled = disabled;
  el("first-run-later").disabled = disabled;
}

/// THE HEADLINE, and the word it deliberately does not contain is "anything".
///
/// It read "I don't know anything about your business yet." until it was put on screen
/// directly after the company picker, where the CEO has just typed his company's name. RichOS
/// therefore knows exactly one thing about his business, and a headline claiming it knows
/// nothing is a small untruth in the first sentence of the product — which is a strange place
/// to spend the trust this whole surface exists to build. Knowing a name is not knowing a
/// business; the body below enumerates what is actually missing.
const FIRST_RUN_HEADLINE = "Let's get me up to speed.";

/// THE OFFER, as onboarding now works (richos-hq wiki/how-richos-works.md, "Onboarding"): a
/// few quick details from him, Rich's team finds out what it can, and Rich comes back with only
/// the questions he alone can answer. Wording approved with the instruction work (the onboarding
/// recovery's delivery draft, confirmed by Tuner on 2026-11-10).
///
///   * No time is named: the research takes as long as it takes, and the CEO ruled out any
///     time promise for it (§159). A minutes figure here was also compared against by Rich.
///   * "You can stop and pick it up later" — said before he can wonder; the saved progress
///     and the Resume state make it true.
///   * It still says NOTHING about the home screen: what is there is a worked example, and
///     copy implying "answer these and watch your company appear" is a lie the product
///     cannot cover.
///
/// IT SURVIVES BEING SPOKEN. "I" is Rich throughout and "you" is the CEO throughout; the
/// pronouns never trade places, which is the one thing that breaks when copy written for a
/// screen is read aloud.
const FIRST_RUN_BODY =
  "Give me a few quick details and I'll find out what I can about you and your business. " +
  "Then I'll come back with the questions only you can answer. You can stop and pick it up later.";

/// WHAT THE SECOND BUTTON DOES, stated beside the button rather than crammed into its label.
/// The write is durable and it stops Rich offering, which "Not now" cannot carry in two
/// syllables and stay speakable. Both halves are here because either alone is misleading:
/// the first without the second reads as a permanent door closing, and the second without the
/// first reads as a button that does nothing.
const FIRST_RUN_CONSEQUENCE =
  "I'll stop offering onboarding. You can ask to start any time.";

/// THE RECEIPT, and it is deliberately not a celebration. He pressed a button that wrote
/// something down; a panel that simply vanished would leave him no way to know whether it
/// did. It names the way back in the same breath, and it is gone at the next launch — the
/// state is `declined` by then, so nothing renders.
const FIRST_RUN_DECLINED_RECEIPT =
  "Left with you. Ask me any time and we'll go through it.";

/// THE ACCEPTANCE, sent as an ordinary message on the ordinary path.
///
/// It goes through `send()` — the same function the composer uses — as a pressed button. It
/// carries only his intent (start, or pick up where he stopped); what Rich then says and asks
/// is in his instruction files (the onboarding skill), never here (§124). Nothing here talks to
/// the interview directly: a second, private route into the same skill would be a second thing
/// to keep in step with it.
const FIRST_RUN_ACCEPT_MESSAGE = "Let's do the onboarding.";
const FIRST_RUN_RESUME_MESSAGE = "Let's pick up onboarding where we stopped.";
const FIRST_RUN_START_LABEL = "Start onboarding";
const FIRST_RUN_RESUME_LABEL = "Resume onboarding";
const FIRST_RUN_PARTIAL_HEADLINE = "Your onboarding is started.";
const FIRST_RUN_PARTIAL_BODY = "What you've shared is kept, so we can pick up where we stopped.";

/// Read where onboarding stands and paint it — or paint nothing, which is the answer in three
/// of the five states.
///
/// `described` and `no-central-folder` render nothing, for different reasons that are worth
/// keeping apart. `described` is the finished state. `no-central-folder` is "nothing has
/// looked" — there is nowhere for his answers to go yet, and offering to write down twenty
/// minutes of answers that have no home is the one thing this notice must never do. The
/// memory question earlier in the first-run chain is the surface that owns that condition.
async function renderFirstRunNotice() {
  const box = el("first-run");
  if (!box) return;
  const context = firstRunContext();
  const ticket = ++firstRunRead;
  const view = await invokeQuiet("onboarding_view");
  if (ticket !== firstRunRead || context !== firstRunContext()) return;
  // Never in the "RichScribe feature" conversation: it holds Rich's dictation message, and the
  // business questions belong to onboarding (Ray on the combined build,
  // esc-20261013T210016Z-20625b89).
  const row = threadRow(activeThreadId);
  if (row && (row.title === DICTATION_FEATURE_TITLE || row.title === DICTATION_FEATURE_TITLE_BEFORE)) {
    box.hidden = true;
    return;
  }
  const entityId = draftEntityId || activeContext && activeContext.entity_id;
  if (view && view.entityId && entityId && view.entityId !== entityId) {
    box.hidden = true;
    return;
  }
  firstRunState = view || null;
  firstRunViewContext = context;
  const pending = view && firstRunActions.get(view.entityId);
  if (pending) {
    firstRunButtons(true);
    if (pending.kind === "start") box.hidden = true;
    return;
  }
  firstRunButtons(false);
  const state = view && view.state;
  if (state !== "not-yet" && state !== "partial" && state !== "unusable") {
    box.hidden = true;
    return;
  }
  box.dataset.state = state;
  el("first-run-error").hidden = true;
  if (state === "unusable") {
    // THE ONE STATE THAT NEEDS A PERSON, and the only one that draws no button — there is
    // nothing here he could press that would fix it, and a control for a thing no control can
    // do teaches him the controls are decorative. BOTH sentences are composed in Rust and
    // rendered as they stand: "I could not read your notes" and "you have no notes" are
    // different statements and this surface is never in a position to substitute one for the
    // other.
    el("first-run-headline").textContent = view.headline || "";
    el("first-run-body").textContent = view.message || "";
    el("first-run-consequence").hidden = true;
    el("first-run-actions").hidden = true;
  } else {
    el("first-run-headline").textContent = state === "partial" ? FIRST_RUN_PARTIAL_HEADLINE : FIRST_RUN_HEADLINE;
    el("first-run-body").textContent = state === "partial" ? FIRST_RUN_PARTIAL_BODY : FIRST_RUN_BODY;
    el("first-run-start").textContent = state === "partial" ? FIRST_RUN_RESUME_LABEL : FIRST_RUN_START_LABEL;
    el("first-run-consequence").textContent = FIRST_RUN_CONSEQUENCE;
    el("first-run-consequence").hidden = false;
    el("first-run-actions").hidden = false;
  }
  box.hidden = false;
}

/// HE ACCEPTS. The notice closes because the conversation now carries the question, and a
/// panel offering what is already happening is clutter.
async function startFirstRunInterview() {
  const view = firstRunState;
  if (!view || !view.entityId || firstRunViewContext !== firstRunContext() || firstRunActions.has(view.entityId)) return;
  const action = { kind: "start", context: firstRunContext() };
  firstRunActions.set(view.entityId, action);
  ++firstRunRead; // a read begun before this press cannot re-open the offer
  firstRunButtons(true);
  el("first-run").hidden = true;
  inputEl.focus();
  // Sent as a PRESSED button, not as his message: he never typed these words, so nothing posts
  // them in his name (product hunt 2026-10-15, finding 14).
  const label = el("first-run-start").textContent.trim() || FIRST_RUN_START_LABEL;
  let sent;
  try {
    sent = await send(view.state === "partial" ? FIRST_RUN_RESUME_MESSAGE : FIRST_RUN_ACCEPT_MESSAGE, { pressed: label });
  } finally {
    firstRunActions.delete(view.entityId);
    if (action.context === firstRunContext()) firstRunButtons(false);
  }
  // Refused: the offer comes back, so the button the notice names is there to press.
  if (sent === false && action.context === firstRunContext()) await renderFirstRunNotice();
}

/// HE SAYS NOT NOW. The write happens FIRST and the panel only changes if it succeeded.
///
/// A refusal keeps the notice open and says so. Closing it on a failed write would put him
/// back in the offered-forever state behind a screen that told him he had settled it, which
/// is the shape of failure this whole line of work exists to remove — reporting success over
/// work that did not happen.
async function declineFirstRunInterview() {
  const view = firstRunState;
  if (!view || !view.entityId || firstRunViewContext !== firstRunContext() || firstRunActions.has(view.entityId)) return;
  const action = { kind: "decline", context: firstRunContext() };
  firstRunActions.set(view.entityId, action);
  ++firstRunRead;
  firstRunButtons(true);
  const err = el("first-run-error");
  err.hidden = true;
  try {
    const answer = await Bridge.invoke("decline_onboarding", { entityId: view.entityId });
    if (action.context !== firstRunContext()) return;
    firstRunState = answer;
    el("first-run").dataset.state = "declined";
    el("first-run-headline").textContent = FIRST_RUN_DECLINED_RECEIPT;
    el("first-run-body").textContent = "";
    el("first-run-consequence").hidden = true;
    el("first-run-actions").hidden = true;
    inputEl.focus();
    // Round 70, step 10: Not now still gets the tools, under the receipt and the greeting.
    maybeOfferTools(true);
  } catch (e) {
    if (action.context !== firstRunContext()) return;
    err.textContent = String(e);
    err.hidden = false;
  } finally {
    firstRunActions.delete(view.entityId);
    if (action.context === firstRunContext()) firstRunButtons(false);
  }
}

el("first-run-start").addEventListener("click", startFirstRunInterview);

/// **"HAVE RICH ASK ME"** on the user's instructions sheet (round 36 screen 1): it goes to the
/// Onboarding conversation (the company on screen's, else the first there is, else the
/// conversation on screen) and asks Rich, as a pressed button the way Start the questions does.
/// The company on screen is `companyOnScreen()`'s: a company's heading or New chat shows that
/// company while `activeContext` still holds the conversation he came from.
/// What he then asks is in his instruction files (the interview skill and `rich.md`), never here.
const HAVE_RICH_ASK_MESSAGE = "Ask me how I want you to work and write my answers down as my instructions.";
window.RichHaveRichAsk = async function (label) {
  const onScreen = companyOnScreen();
  const named = allRows().filter((t) => t.title === "Onboarding" && t.entity_id);
  const row = named.find((t) => t.entity_id === onScreen) || named[0] || null;
  if (row) await openThread(row.id);
  return send(HAVE_RICH_ASK_MESSAGE, { pressed: label || "Have Rich ask me" });
};
el("first-run-later").addEventListener("click", declineFirstRunInterview);

/// RE-READ WHERE ONBOARDING STANDS. Same contract as `__RICHOS_HISTORY_NOTICE__`: no
/// arguments, no invented state, calls the same command the boot path calls and paints
/// whatever comes back — so a suite can never put a notice on screen the backend did not
/// produce.
window.__RICHOS_FIRST_RUN__ = () => renderFirstRunNotice();

/// WHERE "NOT NOW" IS REMEMBERED — audit-7 row 13, and the honest fallback rather than the
/// right home for it.
///
/// THE RIGHT HOME IS `config.rs`. Every other durable preference in this window is a Rust
/// `ConfigStore` value with a `localStorage` mirror in front of it for the first paint, and
/// this one has no backend field to mirror. Adding one is `richos-core`, which this branch is
/// not permitted to touch, so what ships is the mirror on its own: it survives a relaunch,
/// which is the whole of the defect, and it is lost if the webview's storage is cleared, which
/// costs him one dismissal. SAID PLAINLY rather than left to be discovered — the durable half
/// is a `memory_setup_declined` flag on the config record, and until it exists this is a
/// per-webview answer and not a per-install one.
const MEMORY_DECLINED_KEY = "richos.memorySetupDeclined";

function memorySetupDeclined() {
  try {
    return window.localStorage.getItem(MEMORY_DECLINED_KEY) === "true";
  } catch (_e) {
    // Storage denied: fall back to asking, which is today's behavior and never a lost offer.
    return false;
  }
}

function rememberMemorySetupDeclined() {
  try {
    window.localStorage.setItem(MEMORY_DECLINED_KEY, "true");
  } catch (_e) {
    /* Then he is asked again next launch, which is the old behavior rather than a new fault. */
  }
}

/// Ask, or say what is wrong, or do nothing at all. Returns true when a dialog opened, so
/// `init` can hold the company question back rather than stacking it.
function maybeAskAboutMemory() {
  if (startupWaitsForHome || !memoryState) return false;
  if (memoryState.state === "none") {
    // **"NOT NOW" IS AN ANSWER, AND IT USED TO BE FORGOTTEN AT EVERY LAUNCH.** Ray saw the
    // corpus sheet twice in one walk, over the home screen both times, and audit-6 saw it
    // before that: on a machine with no memory folder this branch had no record of a decline,
    // so it re-asked forever. It is the same defect the `no-compiler` branch immediately below
    // was fixed for on 2026-09-04 — "on a provisioned machine with no compiler that is EVERY
    // launch forever ... a permanent interruption rather than a one-time notice" — and this,
    // the branch above it, was left with it.
    //
    // THE OFFER IS NOT LOST BY GOING QUIET. A question that stops being asked and leaves no way
    // to answer it would trade a nag for a dead end, and the affordance rule would be right to
    // refuse it — so the settings menu carries a `Memory folder` row (`registerMemory` below),
    // which opens this same sheet in whatever state the backend reports. That row is the
    // control this state now names.
    if (memorySetupDeclined()) return false;
    openMemorySetup(MEMORY_ASK, null, { canProvision: true });
    return true;
  }
  // `no-compiler` — SAID ONCE, WHEN HE ASKS FOR IT, AND NEVER AS A NAG.
  //
  // This branch used to open the dialog at every launch. On a provisioned machine with no
  // compiler that is EVERY launch forever, so ray-opus-a1's first run found a permanent
  // interruption rather than a one-time notice (finding 4, 2026-09-04) — and now that the
  // sentence honestly ends "there's nothing for you to install and nothing for you to fix",
  // repeating it every time he opens the app is the exact opposite of what it says.
  //
  // It is still shown at the moment it is the ANSWER TO SOMETHING HE DID: `provisionMemory`
  // renders it the instant he presses "Set it up" and the corpus comes back unreadable. What
  // is gone is the unprompted repeat.
  //
  // The same reasoning `unusable` has always had, and `ready`'s: an operator's problem with
  // its own boot line and no sentence worth interrupting him with, since nothing in the
  // window can act on it.
  return false;
}

/// **A RELAUNCH OPENS ON THE HOME SCREEN, EVERY TIME** (Ray's check of nightly 57, 2026-10-15,
/// `feedback/r19-again-run1-memory-question.png` against `r19-again-run2.png`). Of two
/// relaunches, one opened on the home screen and one on the last conversation with the memory
/// question up: that question was still owed there, and `home.js` gets out of the way of any
/// sheet on the desk (`giveWayToOpenDeskSheet`). Any question a start puts up does the same: the
/// setup sheet (an update that needs a different engine included), the memory question, the
/// company question and the company picker. So on a relaunch they all wait while the home screen
/// is up and are asked the moment he goes in, in FIRST_RUN_ORDER and one at a time, by the same
/// hand-offs as always (`closeSetupSheet` asks the memory question, `closeMemorySetup` the
/// company question).
///
/// **The very first start is not a relaunch** and asks at once, as it always has: the first-run
/// questions come one after another from the moment the app opens. A relaunch is a start whose
/// launch record says it is the second or later (`launch.rs` `start_ordinal`), or a restart
/// after a run that did not end cleanly; no record reads as the first start, as `splash.js`
/// `launchOrdinal` reads it.
///
/// While `startupWaitsForHome` is set, `maybeAskAboutSetup` and `maybeAskAboutMemory` ask
/// nothing: the start's questions are this function's to ask.
let startupWaitsForHome = false;
let pickerAfterHome = false;

function homeIsUp() {
  return !!(window.RichHome && window.RichHome.isOpen && window.RichHome.isOpen());
}

function relaunched() {
  const launch = window.__RICHOS_LAUNCH__;
  if (!launch) return false;
  // A start after a run that did not end cleanly is a relaunch too, and carries no ordinal
  // (`launch.rs`: "a crash-restart is not the Nth start"). Measured in the test VM: a relaunch
  // stopped by its pid came back as one and left the home screen for the company question.
  return launch.kind === "crash-restart" || (typeof launch.ordinal === "number" && launch.ordinal > 1);
}

function askStartupQuestionsOffHome() {
  // `body.home-open` is the home screen's own mark of being up (`home.js` `show`/`hide`).
  const watch = new MutationObserver(() => {
    if (homeIsUp()) return;
    watch.disconnect();
    startupWaitsForHome = false;
    if (maybeAskAboutSetup()) {
      memoryQuestionDeferred = true;
      return;
    }
    if (maybeAskAboutMemory()) return;
    if (companyQuestionDeferred) {
      companyQuestionDeferred = false;
      requireCompanyChoice();
    } else if (pickerAfterHome) {
      pickerAfterHome = false;
      // A chat opened by hand wins. If he went to another page, wait for Chats.
      if (!nothingChosen() || !needsLaunchChat()) return;
      if (window.RichNavRail && window.RichNavRail.page !== "chats") {
        companyQuestionWaits = true;
      } else {
        startNewThreadFlow();
      }
    }
  });
  watch.observe(document.body, { attributes: true, attributeFilter: ["class"] });
}

function openMemorySetup(note, location, opts) {
  memorySetupNoteEl.textContent = note;
  memorySetupLocationEl.replaceChildren(location ? wrapPathText(location) : document.createDocumentFragment());
  memorySetupLocationEl.hidden = !location;
  memorySetupGoEl.hidden = !opts.canProvision;
  memorySetupLaterEl.hidden = !opts.canProvision;
  memorySetupCloseEl.hidden = opts.canProvision;
  memorySetupEl.hidden = false;
  const first = opts.canProvision ? memorySetupGoEl : memorySetupCloseEl;
  first.focus();
}

function closeMemorySetup() {
  memorySetupEl.hidden = true;
  // The question that was held back, asked now rather than never. Without this line a
  // launch with no memory AND no company would answer one and silently drop the other.
  if (companyQuestionDeferred) {
    companyQuestionDeferred = false;
    requireCompanyChoice();
  } else {
    inputEl.focus();
  }
}

/// HE SAYS YES. The location goes to the backend EXACTLY as it was shown to him, and a
/// refusal is rendered as it stands — `provision`'s messages are written for a human and
/// name the thing to do ("that folder already has things in it", "that is inside the
/// product checkout"), so paraphrasing one would lose the instruction.
async function provisionMemory() {
  memorySetupGoEl.disabled = true;
  let next;
  // THE PATH HE WAS ASKED ABOUT, HELD ONCE. It is the argument the command is given and the
  // string the next screen shows — one variable, not two reads that happen to agree.
  //
  // THE DEFECT THIS CLOSES (ray-opus-a1, first run of the installed v1.0.0, 2026-09-04): the
  // sheet asked about the folder in his home directory, he pressed the button, and the result
  // named the pointer in Application Support instead — a different location from the one he
  // agreed to, on the one screen that is explicitly about trusting this app with his data.
  // Nothing had moved: provision writes a symlink beside the corpus and the re-resolution
  // finds that symlink first, so the answer comes back under the alias's name. The folder is
  // right and the SENTENCE was wrong, and a careful person reading it concludes he was
  // overruled about where his record lives.
  //
  // (No path is spelled out in this file. The suite forbids a corpus path in the surface at
  // all — the location comes from the backend or not at all — and a path in a COMMENT is a
  // second opinion waiting to drift from the one on screen.)
  const consented = memoryState.offered_location;
  try {
    next = await Bridge.invoke("provision_memory", { location: consented });
  } catch (e) {
    memorySetupNoteEl.textContent = String(e);
    memorySetupGoEl.disabled = false;
    return;
  }
  memoryState = next;
  memorySetupGoEl.disabled = false;
  // THE DESK STATE IS RE-READ, because `loro_available` was answered at boot and the answer
  // has just changed. `provision_memory` now installs the correction desk into the running
  // app (`main.rs::install_correction_desk`) instead of asking him to relaunch, so the
  // backend says `true` from this moment on — and a cached `false` in `deskState` would put
  // "this install has no company memory it can write to" in front of a man who has just
  // watched it be created. `refreshDesk` is idempotent and this is the one moment the fact
  // it caches is known to be stale.
  await refreshDesk();
  // A YES THAT WORKED NEEDS NO SECOND BOX (product hunt 2026-10-15, finding 15): the sheet
  // closes and the next first-run question, if one was held back, is asked. That holds when
  // the folder was made and the part that reads it is not on this Mac yet (no engine, the
  // setup sheet answered "Not now"): MEMORY_NO_READER asks nothing of him, and the
  // "Memory folder" row in the settings menu still says it when he looks.
  closeMemorySetup();
}

memorySetupGoEl.addEventListener("click", provisionMemory);
// "NOT NOW" IS THE ANSWER THAT GETS REMEMBERED, and only this control records it — audit-7 row
// 13. `Close`, the scrim and Escape all dismiss the sheet in its DONE state, which is a
// different screen with nothing to decline; recording a decline there would suppress an offer
// he had just accepted. It records at the press rather than inside `closeMemorySetup` for that
// reason, and `provisionMemory` never touches the flag at all.
memorySetupLaterEl.addEventListener("click", () => {
  rememberMemorySetupDeclined();
  closeMemorySetup();
});
memorySetupCloseEl.addEventListener("click", closeMemorySetup);
memorySetupEl.addEventListener("click", (e) => {
  if (e.target === memorySetupEl) closeMemorySetup();
});

/// THE WAY BACK TO AN OFFER HE PUT OFF (audit-7 row 13). §15's universal settings menu already
/// carries `Connected repositories` and `Account connection`; this is the third of the same
/// kind, in the app's own word for it — `provisionMemory`'s finished heading is "Your memory
/// folder."
///
/// It opens the sheet in whatever state the backend reports, re-read at the press rather than
/// from the boot's answer: `provision_memory` can be run from this window, so the answer can
/// have changed since launch. An unreadable `memory_status` says so in the sheet rather than
/// leaving the row dead.
/// The sentence for `unusable`, and it is the ONE string this row needed that did not already
/// exist. `MemoryStatus` has four states; `MEMORY_ASK`, `MEMORY_DONE` and `MEMORY_NO_READER`
/// cover three, and `unusable` had none because the boot path deliberately says nothing for it
/// ("an operator's problem with its own boot line and no sentence worth interrupting him with").
/// A row he presses himself has to answer, so it answers in the same register as
/// `MEMORY_NO_READER`: what does not work, what still does, and that nothing is required of him.
/// `detail` is the machine-facing half and stays off this screen, exactly as `MemoryStatus`'s own
/// doc comment says it must.
const MEMORY_UNUSABLE =
  "That folder is there and I couldn't use it. Everything else works as it does now: our " +
  "conversations are kept somewhere else and are untouched and there's nothing for you to fix.";

window.RichSettings.registerMemory({
  open: async () => {
    const fresh = await invokeQuiet("memory_status");
    if (fresh) memoryState = fresh;
    if (!memoryState) {
      openMemorySetup("I couldn't read where your memory is kept just now. Nothing has changed.", null, {
        canProvision: false,
      });
      return;
    }
    if (memoryState.state === "none") {
      openMemorySetup(MEMORY_ASK, null, { canProvision: true });
      return;
    }
    memorySetupTitleEl.textContent = "Your memory folder.";
    // The state's own sentence, never a guess: `ready`, `no-compiler` and `unusable` are three
    // different facts and `MemoryStatus`'s own doc comment says why collapsing two of them would
    // "offer to create a corpus he already has".
    const note =
      memoryState.state === "ready"
        ? MEMORY_DONE
        : memoryState.state === "no-compiler"
          ? MEMORY_NO_READER
          : MEMORY_UNUSABLE;
    // `root`, which is where it actually IS — and from the backend, never composed here: the
    // acceptance suite forbids a corpus path in this surface that the backend did not supply.
    openMemorySetup(note, memoryState.root || null, { canProvision: false });
  },
});

// ---------------------------------------------------------------------------------------
// Search (§3.4) — a command-palette overlay, grouped by entity, fully keyboard-driven, with
// the Documents section, RichFinder and Require quoted text of the search PRD v3.1, built
// as the CEO's chosen design shows them (richos-hq `design/mockups/rounds/round-26/`).
//
// Two commands answer one query. `search_nav` matches companies, threads and messages and is
// unchanged by either checkbox (the PRD: *"Existing entity, thread and message search keeps
// its current behavior in both modes"*). `search_documents` returns the Documents section, a
// page at a time; more pages load as the list is scrolled, never through page controls.
//
// REQUEST IDENTITY. Every search takes a ticket (`searchState.gen`) and a reply is drawn only
// if its ticket is still the latest: typing, toggling either checkbox, scrolling for more and
// closing the palette all move the ticket, so a late reply cannot bring back an older query or
// mode (the PRD's request-identity guarantee, for both checkbox modes).
// ---------------------------------------------------------------------------------------
const searchSuperEl = el("srch-super");
const searchStrictEl = el("srch-strict");
const searchHeadEl = el("srch-head");
const searchCountEl = el("srch-count");
const searchStatusEl = el("srch-status");
const searchStatusTextEl = el("srch-status-text");
const searchProgressEl = el("srch-progress");
const searchHintEl = el("search-hint");
const searchSourceOptionsEl = el("srch-source-options");
const searchSourceNoteEl = el("srch-source-note");
const searchSourceSettingsEl = el("srch-source-settings");
const searchCoverageNoteEl = el("srch-coverage-note");
const searchPanelEl = searchOverlayEl.querySelector(".overlay-panel--search");
const SEARCH_SIZE_KEY = "richos.richfinder.results-size";
const SEARCH_GUTTER = 12;
const previousSearchSize = readJsonLocal(SEARCH_SIZE_KEY);
let searchResultsSize = ["width", "height"].every((axis) =>
  Number.isFinite(previousSearchSize?.[axis]) && previousSearchSize[axis] > 0) ? previousSearchSize : null;
let searchSizeAnimation = null;
let searchResizeDrag = null;

const SEARCH_PAGE = 12;
const searchState = {
  // A reloaded webview starts with a ticket newer than the previous page.
  gen: Math.floor(performance.timeOrigin * 1024),
  open: false,
  navHits: [],
  savedViews: [],
  conversations: null,
  conversationTimer: null,
  companyMemory: null,
  companyMemoryTimer: null,
  memoryDetail: null,
  memoryUnavailable: false,
  docs: [],
  total: 0,
  resp: null,
  items: [],
  primaryCount: 0,
  recordNodes: [],
  active: -1,
  renderedQuery: "",
  openWhenReady: false,
  timer: null,
  more: null,
  status: null,
  statusTimer: null,
  /// Where the next page of documents starts in the whole ranked list.
  nextOffset: 0,
  /// The index generation the shown list was ranked by (the service's `status.generation`).
  sourceGen: null,
  sourceEpoch: 0,
  sources: null,
  sourceSelection: null,
  docsPending: false,
  scopeNotice: "",
};

function searchReducedMotion() {
  return window.matchMedia("(prefers-reduced-motion: reduce)").matches;
}

function sizeSearchPanel(size, left = "", top = "") {
  searchPanelEl.classList.toggle("is-sized", size !== null);
  searchPanelEl.style.setProperty("--srch-width", size ? size.width + "px" : "");
  searchPanelEl.style.setProperty("--srch-height", size ? size.height + "px" : "");
  searchPanelEl.style.setProperty("--srch-left", left);
  searchPanelEl.style.setProperty("--srch-top", top);
}

function searchPanelFrame() {
  const style = getComputedStyle(searchPanelEl);
  return { width: style.width, height: style.height, left: style.left, top: style.top, maxHeight: "none" };
}

function recordSearchSize(outcome, { width, height }, started) {
  void Bridge.invoke("search_palette_size_diagnostic", {
    outcome, width: Math.round(width), height: Math.round(height), elapsedMs: performance.now() - started,
  }).catch(() => {});
}

function animateSearchSize(before, restored) {
  searchSizeAnimation?.cancel();
  const target = searchPanelFrame();
  const size = searchPanelEl.getBoundingClientRect();
  const started = performance.now();
  const finish = () => {
    if (!restored) return;
    const limited = size.width + 0.5 < restored.width || size.height + 0.5 < restored.height;
    recordSearchSize(limited ? "limited" : "restored", size, started);
  };
  if (searchReducedMotion() || Object.keys(target).every((key) => target[key] === before[key])) {
    finish();
    return;
  }
  searchSizeAnimation = searchPanelEl.animate([before, target], {
    duration: 200, easing: "cubic-bezier(0.2, 0, 0, 1)",
  });
  void searchSizeAnimation.finished.then(finish, () => {});
}

function stopSearchResize() {
  const drag = searchResizeDrag;
  searchResizeDrag = null;
  searchOverlayEl.classList.remove("is-resizing");
  searchOverlayEl.style.removeProperty("--srch-cursor");
  if (drag?.handle.hasPointerCapture(drag.pointerId)) drag.handle.releasePointerCapture(drag.pointerId);
}

function beginSearchResize(event) {
  if (event.button !== 0 || !event.isPrimary || searchResizeDrag) return;
  const handle = event.currentTarget;
  const edge = handle.dataset.edge;
  const frame = searchPanelFrame();
  const rect = searchPanelEl.getBoundingClientRect();
  const bounds = searchOverlayEl.getBoundingClientRect();
  const left = searchPanelEl.style.getPropertyValue("--srch-left");
  const top = searchPanelEl.style.getPropertyValue("--srch-top");
  searchSizeAnimation?.cancel();
  sizeSearchPanel(rect, frame.left, frame.top);
  searchResizeDrag = {
    handle, pointerId: event.pointerId, rect, bounds, left, top,
    x: event.clientX, y: event.clientY, started: performance.now(),
    west: edge.includes("w"), east: edge.includes("e"), north: edge.includes("n"), south: edge.includes("s"),
  };
  searchOverlayEl.style.setProperty("--srch-cursor", getComputedStyle(handle).cursor);
  searchOverlayEl.classList.add("is-resizing");
  handle.setPointerCapture(event.pointerId);
  event.preventDefault();
}

function moveSearchResize(event) {
  const drag = searchResizeDrag;
  if (!drag || drag.pointerId !== event.pointerId) return;
  const { rect, bounds } = drag;
  const dx = event.clientX - drag.x;
  const dy = event.clientY - drag.y;
  const minWidth = Math.min(600, rect.width);
  const minHeight = Math.min(320, rect.height);
  const left = drag.west ? Math.max(bounds.left + SEARCH_GUTTER, Math.min(rect.left + dx, rect.right - minWidth)) : rect.left;
  const right = drag.east ? Math.min(bounds.right - SEARCH_GUTTER, Math.max(rect.right + dx, rect.left + minWidth)) : rect.right;
  const top = drag.north ? Math.max(bounds.top + SEARCH_GUTTER, Math.min(rect.top + dy, rect.bottom - minHeight)) : rect.top;
  const bottom = drag.south ? Math.min(bounds.bottom - SEARCH_GUTTER, Math.max(rect.bottom + dy, rect.top + minHeight)) : rect.bottom;
  const size = { width: right - left, height: bottom - top };
  const centeredLeft = bounds.left + (bounds.width - size.width) / 2;
  const normalTop = bounds.top + parseFloat(getComputedStyle(searchOverlayEl).paddingTop);
  sizeSearchPanel(size, (left - centeredLeft) + "px", (top - normalTop) + "px");
}

function endSearchResize(event) {
  const drag = searchResizeDrag;
  if (!drag || drag.pointerId !== event.pointerId) return;
  const { width, height } = searchPanelEl.getBoundingClientRect();
  stopSearchResize();
  if (event.type !== "pointerup" || (width === drag.rect.width && height === drag.rect.height)) {
    sizeSearchPanel(searchResultsSize, drag.left, drag.top);
    return;
  }
  searchResultsSize = { width, height };
  const saved = writeJsonLocal(SEARCH_SIZE_KEY, searchResultsSize);
  recordSearchSize(saved ? "saved" : "save_failed", searchResultsSize, drag.started);
}

for (const handle of searchPanelEl.querySelectorAll(".srch-resize")) {
  handle.addEventListener("pointerdown", beginSearchResize);
  handle.addEventListener("pointermove", moveSearchResize);
  for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) handle.addEventListener(type, endSearchResize);
}

window.addEventListener("resize", () => {
  if (!searchPanelEl.classList.contains("is-results")) return;
  stopSearchResize();
  searchSizeAnimation?.cancel();
  sizeSearchPanel(searchResultsSize);
});

function openSearch() {
  window.RichNavMore?.stepAside();
  stopSearchResize();
  searchSizeAnimation?.cancel();
  searchPanelEl.classList.remove("is-results");
  sizeSearchPanel(null);
  searchOverlayEl.hidden = false;
  searchState.open = true;
  searchState.gen += 1;
  searchInputEl.value = "";
  // The PRD's initial state, every time the palette opens: RichFinder checked, Require
  // quoted text unchecked. Kept as chosen while the palette stays open.
  searchSuperEl.checked = true;
  searchStrictEl.checked = false;
  searchResultsEl.innerHTML = "";
  searchState.items = [];
  searchState.primaryCount = 0;
  searchState.recordNodes = [];
  searchState.active = -1;
  searchState.renderedQuery = "";
  searchState.openWhenReady = false;
  searchState.navHits = [];
  searchState.savedViews = [];
  searchState.calls = null;
  searchState.conversations = null;
  searchState.companyMemory = null;
  searchState.memoryDetail = null;
  searchState.memoryUnavailable = false;
  searchState.docs = [];
  searchState.sourceGen = null;
  searchState.sources = null;
  searchState.sourceSelection = null;
  searchState.docsPending = false;
  searchState.scopeNotice = "";
  searchState.status = null;
  searchHintEl.hidden = false;
  searchCountEl.textContent = "";
  searchCountEl.classList.add("is-empty");
  searchInputEl.setAttribute("aria-expanded", "false");
  searchInputEl.removeAttribute("aria-activedescendant");
  searchInputEl.focus();
  paintSearchSources();
  void refreshSearchSources();
  refreshSearchStatus();
}

/// The navigation rail's RichFinder item opens the palette ⌘K opens (round 58).
let projectShortcut = null;
let projectShortcutRead = 0;
let projectShortcutRefreshing = false;

function matchesProjectShortcut(event) {
  if (projectShortcutRefreshing || event.isComposing || event.repeat) return false;
  if (projectShortcut === null) {
    return (event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k";
  }
  const chord = projectShortcut;
  if (!chord.enabled) return false;
  if (chord.controlAlias && event.ctrlKey && !event.altKey && !event.shiftKey && !event.metaKey &&
      (event.code === "KeyK" || (!event.code && event.key.toLowerCase() === "k"))) return true;
  return event.ctrlKey === chord.control && event.altKey === chord.option &&
    event.shiftKey === chord.shift && event.metaKey === chord.command &&
    (chord.code && event.code ? event.code === chord.code : event.key.toLowerCase() === chord.key);
}

async function refreshProjectShortcut() {
  if (!IS_MAC || Bridge.isMock) return;
  const ticket = ++projectShortcutRead;
  projectShortcutRefreshing = true;
  const state = await invokeQuiet("richdesktop_settings", { change: null });
  if (ticket !== projectShortcutRead) return;
  projectShortcutRefreshing = false;
  if (!state?.projectShortcut) return;
  projectShortcut = state.projectShortcut;
  const chord = projectShortcut;
  const label = chord.enabled ? chord.label : "";
  const finder = document.getElementById("nr-finder");
  const legacyButton = document.getElementById("nav-search");
  if (finder) finder.dataset.kbd = label;
  const badge = document.getElementById("nav-search-kbd");
  if (badge) {
    badge.textContent = label;
    badge.hidden = !label;
  }
  const spoken = [chord.control && "Control", chord.option && "Alt", chord.shift && "Shift",
    chord.command && "Meta", chord.key === " " ? "Space" : chord.key?.toUpperCase()].filter(Boolean).join("+");
  for (const button of [finder, legacyButton]) {
    if (label) button?.setAttribute("aria-keyshortcuts", chord.controlAlias ? spoken + " Control+K" : spoken);
    else button?.removeAttribute("aria-keyshortcuts");
  }
}

window.RichSearch = {
  open: () => openSearch(), matchesShortcut: matchesProjectShortcut,
  refreshCalls() {
    if (!searchState.open || !searchInputEl.value.trim()) return;
    searchState.calls = null;
    if (searchState.renderedQuery) renderSearchRecords();
    void runSearch(false);
  }
};
window.addEventListener("focus", refreshProjectShortcut);
void refreshProjectShortcut();

function closeSearch() {
  stopSearchResize();
  searchSizeAnimation?.cancel();
  searchOverlayEl.hidden = true;
  searchState.open = false;
  searchState.sourceEpoch++;
  invalidateSearch();
  clearTimeout(searchState.timer);
  if (searchState.more) {
    searchState.more.disconnect();
    searchState.more = null;
  }
  clearTimeout(searchState.statusTimer);
  clearTimeout(searchState.conversationTimer);
  clearTimeout(searchState.companyMemoryTimer);
  searchInputEl.setAttribute("aria-expanded", "false");
}

function relativeDate(ms) {
  if (!ms) return "";
  const mins = Math.floor((Date.now() - ms) / 60000);
  if (mins < 1) return "just now";
  if (mins < 60) return mins + "m ago";
  const hours = Math.floor(mins / 60);
  if (hours < 24) return hours + "h ago";
  return Math.floor(hours / 24) + "d ago";
}

const SEARCH_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
function searchDate(ms) {
  if (!ms) return "";
  const d = new Date(ms);
  return SEARCH_MONTHS[d.getMonth()] + " " + d.getDate() + ", " + d.getFullYear();
}

function searchNumber(n) {
  return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
}

// ---- the status line ------------------------------------------------------------------

function paintSearchSources() {
  if (deferWhilePressed(searchSourceOptionsEl, paintSearchSources)) return;
  const sources = searchState.sources;
  const focused = searchSourceOptionsEl.contains(document.activeElement) ? document.activeElement.value : null;
  let restore = null;
  const options = document.createDocumentFragment();
  const available = (sources || []).filter(source => !source.unavailable).length;
  for (const { id, name, path, files, unavailable } of sources || []) {
    const label = searchNode("label", "srch-check");
    label.title = path;
    const box = document.createElement("input");
    box.type = "checkbox";
    box.value = id;
    box.disabled = !!unavailable;
    box.checked = !unavailable && (searchState.sourceSelection === null || searchState.sourceSelection.has(id));
    box.addEventListener("change", () => {
      const checked = [...searchSourceOptionsEl.querySelectorAll("input:checked")];
      searchState.sourceSelection = checked.length === available ? null : new Set(checked.map((item) => item.value));
      paintSearchSourceNote();
      refreshScopedSearch();
    });
    label.append(box, searchNode("span", "srch-source-name", name));
    label.appendChild(searchNode("span", "srch-source-count", unavailable || searchNumber(files ?? 0)));
    if (id === focused && !unavailable) restore = box;
    options.appendChild(label);
  }
  searchSourceOptionsEl.replaceChildren(options);
  if (focused) (restore || searchSourceSettingsEl).focus();
  paintSearchSourceNote();
}

function paintSearchCoverage() {
  const unavailable = (searchState.sources || []).filter(source => source.unavailable);
  const count = Math.max(searchState.status?.unavailable_folders || 0, unavailable.length);
  const notes = [searchState.scopeNotice].filter(Boolean);
  if (count) {
    const names = unavailable.map(source => source.name + " · " + source.unavailable).join(", ");
    notes.push(searchNumber(count) + (count === 1 ? " folder was not searched." : " folders were not searched."));
    if (names) notes.push(names);
  }
  searchCoverageNoteEl.textContent = notes.join(" ");
  searchCoverageNoteEl.hidden = !notes.length;
}

function paintSearchSourceNote() {
  const sources = searchState.sources;
  const folder = searchState.status?.folder?.state;
  const hasSources = sources?.some(source => !source.unavailable);
  searchSourceSettingsEl.textContent = hasSources ? "Change saved folders" : "Choose folders…";
  searchSourceNoteEl.textContent = sources === null || folder === "loading"
    ? "Reading search folders…"
    : !hasSources ? "No folders are available for document search."
    : searchState.sourceSelection?.size === 0 ? "No folders selected for this search."
    : "Uncheck a folder to narrow this search.";
  paintSearchCoverage();
}

async function refreshSearchSources() {
  const epoch = ++searchState.sourceEpoch;
  const rows = await Bridge.invoke("search_document_sources").catch(() => []);
  if (!searchState.open || epoch !== searchState.sourceEpoch) return;
  searchState.sources = Array.isArray(rows) ? rows : [];
  paintSearchSources();
}

function refreshScopedSearch() {
  clearTimeout(searchState.timer);
  invalidateSearch();
  searchState.docs = [];
  searchState.resp = null;
  searchState.total = searchState.nextOffset = 0;
  searchState.sourceGen = null;
  if (searchInputEl.value.trim()) {
    searchState.docsPending = true;
    searchCountEl.classList.add("is-empty");
    if (searchPanelEl.classList.contains("is-results")) renderSearchResults(null);
    void runSearch(false);
  }
}

searchSourceSettingsEl.addEventListener("click", () => window.RichFinderFolders.open());
window.addEventListener("richfinder:folders-changed", (event) => {
  if (!searchState.open) return;
  const removed = searchState.docs.length;
  searchState.scopeNotice = event.detail?.mode === "off"
    ? "Search folders cleared. Document results were removed."
    : removed ? "Your search folders changed. Previous document results were removed."
    : "Your search folders changed.";
  searchState.sources = null;
  searchState.sourceSelection = null;
  paintSearchSources();
  refreshScopedSearch();
  void refreshSearchSources();
  void refreshSearchStatus();
});

async function refreshSearchStatus() {
  clearTimeout(searchState.statusTimer);
  const sourceEpoch = searchState.sourceEpoch;
  let status = null;
  try {
    status = await Bridge.invoke("search_documents_status");
  } catch (_e) {
    status = null;
  }
  if (!searchState.open || sourceEpoch !== searchState.sourceEpoch) return;
  const previousFolder = searchState.status?.folder?.state;
  if (status && (!searchState.status || status.generation >= searchState.status.generation)) {
    searchState.status = status;
  }
  status = searchState.status;
  paintSearchStatus();
  paintSearchSourceNote();
  // Each batch the index completes makes a newer generation, which can rank a newly searchable
  // document first. A list built from an older one is asked again from its first page, never
  // left as it was or extended with the newer ranking (newer only: a status read can lag the
  // reply the list was built from).
  if (status && searchState.sourceGen != null && status.generation > searchState.sourceGen && searchInputEl.value.trim()) {
    runSearch(true);
  }
  // While the folder is being read or the index built, the counts move: look again.
  const meaning = status && status.meaning && status.meaning.state;
  const folder = status && status.folder && status.folder.state;
  if (previousFolder === "loading" && folder !== "loading") void refreshSearchSources();
  if (folder === "loading" || meaning === "starting" || meaning === "indexing") {
    searchState.statusTimer = setTimeout(refreshSearchStatus, 1000);
  }
}

function searchFolderFiles() {
  const f = searchState.status && searchState.status.folder;
  return f && f.state === "ready" ? f.files : 0;
}

function paintSearchStatus() {
  const s = searchState.status;
  const folder = s ? s.folder : { state: "none" };
  const meaning = s ? s.meaning : { state: "unavailable", reason: "" };
  let kind = "";
  let text = "";
  let title = s ? "Index kept in " + s.index_location : "";
  let progress = 0;
  if (folder.state === "none") {
    kind = "is-nofolder";
    text = "No search folder configured";
  } else if (folder.state === "error") {
    kind = "is-nofolder";
    text = folder.message;
  } else if (folder.state === "loading") {
    kind = "is-indexing";
    text = "Reading the search folder…";
  } else if (!searchSuperEl.checked) {
    kind = "is-text";
    text = "Text search · " + searchNumber(folder.files) + " files";
  } else if (meaning.state === "unavailable") {
    kind = "is-unavailable";
    text = "RichFinder unavailable; showing text matches";
    title = meaning.reason;
  } else if (meaning.state === "indexing") {
    kind = "is-indexing";
    text = "RichFinder indexing · " + searchNumber(meaning.files_done) + " of " + searchNumber(meaning.files_total) + " files";
    progress = meaning.passages_total ? meaning.passages_done / meaning.passages_total : 0;
  } else if (meaning.state === "starting") {
    kind = "is-indexing";
    text = "RichFinder starting…";
  } else {
    text = "RichFinder ready · " + searchNumber(meaning.files) + " files";
  }
  searchStatusEl.className = "srch-status" + (kind ? " " + kind : "");
  searchStatusTextEl.textContent = text;
  searchStatusEl.title = title || "";
  searchHeadEl.classList.toggle("is-indexing", kind === "is-indexing" && searchSuperEl.checked);
  searchProgressEl.style.width = Math.round(progress * 100) + "%";
}

function searchModeLabel(resp) {
  const folder = resp?.status?.folder || searchState.status?.folder;
  if (!resp || (folder && folder.state !== "ready")) return "";
  let m = resp.effective.super_finder ? "meaning and words" : "words only";
  if (resp.requested.super_finder && !resp.effective.super_finder) m = "words only, RichFinder unavailable";
  if (resp.requested.strict) m += " · quoted text required";
  return m;
}

// ---- marking the query's words and quoted text in a passage ---------------------------

function searchEscapeRe(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/// The text as nodes, with the query's words (`mark`) and quoted spans (`mark.q`) lifted,
/// clipped to `clip` characters around the first mark when `clip` is set. Built from text
/// nodes only: a document's own characters never become markup.
function searchMarked(text, resp, clip) {
  const ranges = [];
  const lower = text.toLowerCase();
  for (const span of (resp && resp.spans) || []) {
    // A span is folded with whitespace collapsed; match it across any run of whitespace.
    const re = new RegExp(span.split(" ").map(searchEscapeRe).join("\\s+"), "gi");
    let m;
    while ((m = re.exec(text)) && m[0].length) ranges.push([m.index, m.index + m[0].length, "q"]);
  }
  for (const w of (resp && resp.words) || []) {
    const re = new RegExp("(^|[^\\p{L}\\p{N}])(" + searchEscapeRe(w) + "(?:s|es)?)(?=$|[^\\p{L}\\p{N}])", "giu");
    let m;
    while ((m = re.exec(lower))) {
      const start = m.index + m[1].length;
      ranges.push([start, start + m[2].length, "w"]);
      re.lastIndex = start + m[2].length;
    }
  }
  ranges.sort((a, b) => a[0] - b[0] || (a[2] === "q" ? -1 : 1));
  const merged = [];
  for (const r of ranges) {
    const last = merged[merged.length - 1];
    if (last && r[0] < last[1]) {
      if (r[2] === "q") last[2] = "q";
      last[1] = Math.max(last[1], r[1]);
    } else merged.push(r.slice());
  }
  let start = 0;
  let end = text.length;
  if (clip && text.length > clip) {
    const first = merged.length ? merged[0][0] : 0;
    start = Math.max(0, first - 70);
    if (start > 0) {
      const sp = text.lastIndexOf(" ", start);
      start = sp > 0 ? sp + 1 : start;
    }
    end = Math.min(text.length, start + clip);
  }
  const frag = document.createDocumentFragment();
  if (start > 0) frag.appendChild(document.createTextNode("…"));
  let pos = start;
  for (const r of merged) {
    if (r[1] <= start || r[0] >= end) continue;
    const a = Math.max(r[0], start);
    const b = Math.min(r[1], end);
    if (a > pos) frag.appendChild(document.createTextNode(text.slice(pos, a)));
    const mark = document.createElement("mark");
    if (r[2] === "q") mark.className = "q";
    mark.textContent = text.slice(a, b);
    frag.appendChild(mark);
    pos = b;
  }
  if (pos < end) frag.appendChild(document.createTextNode(text.slice(pos, end)));
  if (end < text.length) frag.appendChild(document.createTextNode("…"));
  return frag;
}

function searchNode(tag, cls, text) {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (text != null) n.textContent = text;
  return n;
}

// ---- rows ------------------------------------------------------------------------------

function searchNavRow(hit) {
  const idx = searchState.items.length;
  const b = searchNode("button", "result-item srch-hit srch-nav");
  b.type = "button";
  b.id = "search-result-" + idx;
  b.setAttribute("role", "option");
  b.dataset.index = String(idx);
  b.dataset.key = hit.kind + ":" + (hit.thread_id || hit.entity_id || "") + ":" + (hit.at || 0);
  const title = searchNode("span", "result-title", hit.kind === "entity" ? hit.entity_label : hit.thread_title || "");
  b.appendChild(title);
  const meta = searchNode("span", "result-meta", [hit.entity_label, relativeDate(hit.at)].filter(Boolean).join(" · "));
  b.appendChild(meta);
  if (hit.excerpt && hit.kind === "message") b.appendChild(searchNode("span", "result-excerpt", hit.excerpt));
  b.setAttribute("aria-label", [title.textContent, "in " + hit.entity_label, hit.excerpt].filter(Boolean).join(", "));
  b.addEventListener("click", () => activateSearchHit(idx));
  searchState.items.push({ key: b.dataset.key, node: b, kind: "nav", hit, generation: searchState.gen });
  return b;
}

function searchSavedViewRow(hit) {
  const index = searchState.items.length;
  const row = searchNode("button", "result-item srch-hit srch-nav");
  row.type = "button";
  row.id = "search-result-" + index;
  row.setAttribute("role", "option");
  row.dataset.index = String(index);
  row.dataset.key = "saved-view:" + hit.id;
  const type = hit.kind === "workspace" ? "Workspace" : hit.kind === "saved_place" ? "Saved place" : "Saved view";
  const detail = [type, hit.workspace].filter(Boolean).join(" · ");
  row.append(searchNode("span", "result-title", hit.name), searchNode("span", "result-meta", detail));
  row.setAttribute("aria-label", hit.name + ", " + detail);
  row.addEventListener("click", () => activateSearchHit(index));
  searchState.items.push({ key: row.dataset.key, node: row, kind: "saved-view", hit, generation: searchState.gen });
  return row;
}

function searchWhy(hit) {
  if (hit.why === "exact") return "exact " + hit.exact.map((s) => "“" + s + "”").join(" ");
  if (hit.why === "both") return "meaning · words";
  return hit.why;
}

function searchDocRow(hit, resp, kind = "doc") {
  const idx = searchState.items.length;
  // `result-item` like every palette row, so a selector for "the rows" means all of them.
  const row = searchNode("div", "result-item srch-hit srch-" + kind);
  row.id = "search-result-" + idx;
  row.setAttribute("role", "option");
  row.tabIndex = -1;
  row.dataset.index = String(idx);
  row.dataset.key = kind + ":" + hit.source_id;
  const top = searchNode("span", "srch-hit-top");
  const title = searchNode("span", "srch-title");
  title.appendChild(searchMarked(hit.title, resp, 0));
  top.appendChild(title);
  top.appendChild(searchNode("span", "srch-date", searchDate(hit.modified_ms)));
  row.appendChild(top);
  const passage = searchNode("span", "srch-passage");
  passage.appendChild(searchMarked(hit.passage.text, resp, 230));
  row.appendChild(passage);
  const src = searchNode("span", "srch-src");
  const why = searchNode("span", "srch-why" + (hit.why === "meaning" ? " is-meaning" : hit.why === "exact" ? " is-exact" : ""), searchWhy(hit));
  src.appendChild(why);
  src.appendChild(searchNode("span", "srch-path", hit.rel_path + (hit.passage.heading ? " · § " + hit.passage.heading : "")));
  row.appendChild(src);
  const open = searchNode("span", "srch-open");
  const inner = searchNode("div");
  const actions = searchNode("span", "srch-actions");
  const btn = searchNode("button", "srch-open-btn");
  btn.type = "button";
  btn.tabIndex = -1;
  const action = { doc: "Open original ", message: "Open message ", memory: "View record " }[kind];
  btn.appendChild(document.createTextNode(action));
  btn.appendChild(searchNode("kbd", null, "⏎"));
  btn.addEventListener("click", (e) => {
    e.stopPropagation();
    activateSearchHit(idx);
  });
  actions.appendChild(btn);
  const fileName = hit.rel_path.split("/").pop();
  actions.appendChild(searchNode("span", "srch-where", kind === "doc" ? "line " + hit.passage.line + " of " + fileName : ""));
  inner.appendChild(actions);
  open.appendChild(inner);
  row.appendChild(open);
  const detail = kind === "memory" && searchState.memoryDetail;
  if (detail && detail.sourceId === hit.source_id) {
    const record = searchNode("span", "srch-note");
    record.appendChild(searchNode("span", "srch-note-title", detail.citation));
    record.appendChild(searchNode("span", "srch-note-line", detail.text));
    if (detail.supersedes) record.appendChild(searchNode("span", "srch-note-line", "Supersedes " + detail.supersedes));
    row.appendChild(record);
  }
  row.setAttribute("aria-label", [hit.title, searchDate(hit.modified_ms), searchWhy(hit), hit.passage.text].join(", "));
  row.addEventListener("click", () => {
    if (searchState.active === idx) activateSearchHit(idx);
    else setSearchActive(idx, true);
  });
  row.addEventListener("dblclick", () => activateSearchHit(idx));
  searchState.items.push({ key: row.dataset.key, node: row, kind, hit, resp, passage: hit.passage.text, generation: searchState.gen });
  return row;
}

function searchNote(title, line) {
  const n = searchNode("div", "srch-note");
  n.setAttribute("role", "note");
  n.appendChild(searchNode("span", "srch-note-title", title));
  if (line) n.appendChild(searchNode("span", "srch-note-line", line));
  return n;
}

function searchDocumentsNote(resp) {
  const folder = searchState.status && searchState.status.folder;
  if (!resp || resp.empty === "no_folder" || (folder && folder.state === "none")) {
    if (folder && folder.state === "error") return searchNote(folder.message, "Companies, threads and conversations are still searched above.");
    if (searchState.sourceSelection !== null && folder?.state === "ready") {
      return searchNote("No selected folders are available for this search.");
    }
    return searchNote("No search folder configured", "Companies, threads and conversations are still searched above.");
  }
  if (resp.empty === "quote_mismatch") {
    return searchNote("The quote marks don’t match.", "Close the quote or remove it; with Require quoted text checked, nothing is relaxed on a guess.");
  }
  if (resp.empty === "no_exact") {
    return searchNote(
      "No document contains " + resp.spans.map((s) => "“" + s + "”").join(" and ") + " word for word.",
      "Uncheck Require quoted text to see related wording" + (resp.effective.super_finder ? " and documents about the same thing." : ".")
    );
  }
  return searchNote(
    "No documents match.",
    resp.effective.super_finder
      ? "Try saying what it was about in other words."
      : "Text search needs one of your words in the file. Check RichFinder to search by what it is about."
  );
}

function searchTail() {
  let t;
  if (searchState.nextOffset < searchState.total) {
    t = searchNode("div", "srch-loading");
    t.appendChild(searchNode("i"));
    t.appendChild(searchNode("span", null, "Loading more…"));
  } else {
    t = searchNode("div", "srch-end", searchState.total > SEARCH_PAGE ? "That’s all " + searchState.total + " documents." : "");
    if (!t.textContent) t.hidden = true;
  }
  t.id = "srch-tail";
  return t;
}

// ---- drawing ---------------------------------------------------------------------------

function renderSearchResults(before) {
  if (deferWhilePressed(searchResultsEl, () => { if (searchState.open) renderSearchResults(); })) return;
  const focused = searchResultsEl.contains(document.activeElement) && document.activeElement.dataset.key;
  const resp = searchState.resp;
  const prevKey = searchState.active >= 0 && searchState.items[searchState.active] ? searchState.items[searchState.active].key : null;
  searchState.items = [];
  const frag = document.createDocumentFragment();
  // §3.4: "Results group by entity."
  const byEntity = new Map();
  for (const hit of searchState.navHits) {
    const key = hit.entity_id;
    if (!byEntity.has(key)) byEntity.set(key, []);
    byEntity.get(key).push(hit);
  }
  for (const [, hits] of sortCompanies([...byEntity], ([id]) => id)) {
    const label = hits[0].entity_label;
    frag.appendChild(searchNode("div", "result-group" + (label === "No entity" ? "" : " result-group--entity"), label));
    for (const hit of hits) frag.appendChild(searchNavRow(hit));
  }
  if (searchState.savedViews.length) {
    frag.appendChild(searchNode("div", "result-group", "Projects & Views"));
    for (const hit of searchState.savedViews) frag.appendChild(searchSavedViewRow(hit));
  }
  const group = searchNode("div", "result-group srch-group");
  group.appendChild(searchNode("span", null, "Documents"));
  group.appendChild(searchNode("span", "srch-group-mode", searchModeLabel(resp)));
  frag.appendChild(group);
  // A page with no documents whose list goes on (every result on it had left the folder) is not
  // "no documents": the tail loads the rest. Only an empty list that has ended says so.
  const more = !!resp && !resp.empty && searchState.nextOffset < searchState.total;
  if (searchState.docsPending) {
    // Remove old document excerpts at once when the user narrows the search.
  } else if (!resp || resp.empty || (!searchState.docs.length && !more)) {
    frag.appendChild(searchDocumentsNote(resp));
  } else {
    for (const hit of searchState.docs) frag.appendChild(searchDocRow(hit, resp));
    frag.appendChild(searchTail());
  }
  searchResultsEl.replaceChildren(frag);
  searchState.recordNodes = [];
  searchState.primaryCount = searchState.items.length;
  searchState.active = -1;
  renderSearchRecords(prevKey);
  if (focused) searchState.items.find(item => item.key === focused)?.node.focus({ preventScroll: true });
  if (before && !searchReducedMotion()) searchFlip(before);
  watchSearchTail();
}

function renderSearchRecords(prevKey = searchState.items[searchState.active]?.key) {
  if (deferWhilePressed(searchResultsEl, () => { if (searchState.open) renderSearchResults(); })) return;
  const focused = searchResultsEl.contains(document.activeElement) && document.activeElement.dataset.key;
  // Later sources can refresh without replacing the document rows or interrupting pagination.
  searchState.items.length = searchState.primaryCount;
  const frag = document.createDocumentFragment();
  const exact = new Set(searchState.navHits.map((hit) => hit.message_source_id));
  const conversations = searchState.conversations;
  const messages = conversations?.hits.filter((hit) => !exact.has(hit.source_id)) || [];
  if (conversations && (messages.length || (conversations.status.folder.state === "loading" && !conversations.hits.length))) {
    const group = searchNode("div", "result-group srch-group");
    group.appendChild(searchNode("span", null, "Conversations"));
    group.appendChild(searchNode("span", "srch-group-mode", searchModeLabel(conversations)));
    frag.appendChild(group);
    if (!messages.length) frag.appendChild(searchNote("Reading conversations…"));
    for (const hit of messages) frag.appendChild(searchDocRow(hit, conversations, "message"));
  }
  const memory = searchState.companyMemory;
  if (searchState.memoryUnavailable || (memory && (memory.hits.length || memory.status.folder.state === "loading"))) {
    const group = searchNode("div", "result-group srch-group");
    group.appendChild(searchNode("span", null, "Company memory"));
    group.appendChild(searchNode("span", "srch-group-mode", searchModeLabel(memory)));
    frag.appendChild(group);
    if (searchState.memoryUnavailable) frag.appendChild(searchNote("Company memory is unavailable."));
    else if (!memory.hits.length) frag.appendChild(searchNote("Reading company memory…"));
    else for (const hit of memory.hits) frag.appendChild(searchDocRow(hit, memory, "memory"));
  }
  const calls = searchState.calls;
  if (calls?.rows?.length || calls?.unavailable || calls?.incomplete) {
    const group = searchNode("div", "result-group srch-group");
    group.appendChild(searchNode("span", null, "Your calls"));
    group.appendChild(searchNode("span", "srch-group-mode", "Text matches"));
    frag.appendChild(group);
    if (calls.incomplete) frag.appendChild(searchNote("Call list incomplete."));
    if (calls.unavailable) {
      const retry = searchNode("button", "desk-btn cc-search-retry", "Search calls again");
      retry.type = "button";
      retry.onclick = () => runSearch(false);
      frag.append(searchNote("Some calls could not be searched."), retry);
    }
    for (const hit of (calls.rows || []).slice(0, SEARCH_PAGE)) {
      const index = searchState.items.length;
      const row = searchNode("button", "result-item srch-hit srch-nav srch-call");
      row.type = "button";
      row.id = "search-result-" + index;
      row.setAttribute("role", "option");
      row.dataset.index = String(index);
      row.dataset.key = "call:" + JSON.stringify([hit.companyId,hit.id]);
      const meta = [hit.companyName || "RichBrief", searchDate(hit.startsAt), hit.detail].filter(Boolean).join(" · ");
      row.append(searchNode("span", "result-title", hit.title), searchNode("span", "result-meta", meta));
      row.addEventListener("click", () => activateSearchHit(index));
      searchState.items.push({ key: row.dataset.key, node: row, kind: "call", hit, generation: searchState.gen });
      frag.appendChild(row);
    }
  }
  for (const node of searchState.recordNodes) node.remove();
  searchState.recordNodes = Array.from(frag.childNodes);
  searchResultsEl.appendChild(frag);
  if (focused) searchState.items.find(item => item.key === focused)?.node.focus({ preventScroll: true });
  searchInputEl.setAttribute("aria-expanded", String(searchState.items.length > 0));
  const kept = searchState.active >= 0 && searchState.active < searchState.primaryCount && searchState.items[searchState.active]?.key === prevKey;
  if (!kept) {
    const idx = searchState.items.findIndex((it) => it.key === prevKey);
    searchState.active = -1;
    setSearchActive(idx >= 0 ? idx : searchState.items.length ? 0 : -1, false);
  }
}

/// A toggle re-sorts the list in front of him: rows that stay slide to their new place, new
/// rows rise in, and a new first document gets a short gold outline (design round 26).
function searchFlip(before) {
  for (const n of searchResultsEl.querySelectorAll(".srch-hit")) {
    const was = before[n.dataset.key];
    if (was == null) {
      n.classList.add("is-new");
      continue;
    }
    const dy = was - n.getBoundingClientRect().top;
    if (!dy) continue;
    n.style.transition = "none";
    n.style.transform = "translateY(" + dy + "px)";
    requestAnimationFrame(() =>
      requestAnimationFrame(() => {
        n.style.transition = "transform .42s cubic-bezier(.22,.61,.36,1)";
        n.style.transform = "";
        setTimeout(() => (n.style.transition = ""), 460);
      })
    );
  }
  const first = searchResultsEl.querySelector(".srch-doc");
  if (first && first.classList.contains("is-new")) first.classList.add("is-flash");
}

function searchSnapshot() {
  const m = {};
  for (const n of searchResultsEl.querySelectorAll(".srch-hit")) m[n.dataset.key] = n.getBoundingClientRect().top;
  return m;
}

function setSearchActive(i, scroll) {
  const old = searchState.items[searchState.active];
  if (old) {
    old.node.classList.remove("is-active");
    old.node.setAttribute("aria-selected", "false");
    if (old.passage !== undefined) {
      old.node.querySelector(".srch-open-btn").tabIndex = -1;
      const p = old.node.querySelector(".srch-passage");
      p.textContent = "";
      p.appendChild(searchMarked(old.passage, old.resp, 230));
    }
  }
  searchState.active = i;
  const it = searchState.items[i];
  if (!it) {
    searchInputEl.removeAttribute("aria-activedescendant");
    return;
  }
  it.node.classList.add("is-active");
  it.node.setAttribute("aria-selected", "true");
  searchInputEl.setAttribute("aria-activedescendant", it.node.id);
  if (it.passage !== undefined) {
    const p = it.node.querySelector(".srch-passage");
    p.textContent = "";
    p.appendChild(searchMarked(it.passage, it.resp, 0));
    it.node.querySelector(".srch-open-btn").tabIndex = 0;
  }
  if (scroll) it.node.scrollIntoView({ block: "nearest" });
}

// ---- running a search ------------------------------------------------------------------

async function runSearch(animate) {
  const gen = ++searchState.gen;
  const query = searchInputEl.value.trim();
  clearTimeout(searchState.conversationTimer);
  clearTimeout(searchState.companyMemoryTimer);
  if (searchState.more) {
    searchState.more.disconnect();
    searchState.more = null;
  }
  if (!query) {
    const before = searchPanelEl.classList.contains("is-results") ? searchPanelFrame() : null;
    stopSearchResize();
    searchPanelEl.classList.remove("is-results");
    sizeSearchPanel(null);
    searchState.docsPending = false;
    searchHintEl.hidden = false;
    searchResultsEl.textContent = "";
    searchState.items = [];
    searchState.primaryCount = 0;
    searchState.recordNodes = [];
    searchState.active = -1;
    searchState.renderedQuery = "";
    searchState.openWhenReady = false;
    searchCountEl.textContent = "";
    searchCountEl.classList.add("is-empty");
    searchInputEl.setAttribute("aria-expanded", "false");
    if (before) animateSearchSize(before, null);
    return;
  }
  searchHeadEl.classList.remove("is-searching");
  void searchHeadEl.offsetWidth;
  searchHeadEl.classList.add("is-searching");
  const started = performance.now();
  const request = { query, super_finder: searchSuperEl.checked, strict: searchStrictEl.checked, offset: 0, limit: SEARCH_PAGE };
  const sourceIds = searchState.sourceSelection === null ? null : [...searchState.sourceSelection];
  const [nav, docs, savedViews] = await Promise.all([
    Bridge.invoke("search_nav", { query, limit: 40 }).catch(() => []),
    Bridge.invoke("search_documents", { request, generation: gen, sourceIds }).catch(() => null),
    Bridge.invoke("richdesktop_search", { query }).catch(() => []),
  ]);
  if (gen !== searchState.gen || !searchState.open) return;
  const firstResponse = !searchPanelEl.classList.contains("is-results");
  const compact = firstResponse ? searchPanelFrame() : null;
  searchHintEl.hidden = true;
  if (firstResponse) {
    searchPanelEl.classList.add("is-results");
    sizeSearchPanel(searchResultsSize);
  }
  const before = animate ? searchSnapshot() : null;
  searchState.navHits = nav || [];
  searchState.savedViews = savedViews || [];
  searchState.calls = null;
  searchState.conversations = null;
  searchState.companyMemory = null;
  searchState.memoryDetail = null;
  searchState.memoryUnavailable = false;
  searchState.resp = docs;
  searchState.docsPending = false;
  searchState.sourceGen = docs && docs.status ? docs.status.generation : null;
  if (sourceIds === null && docs?.status && docs.status.generation > (searchState.status?.generation ?? -1)) {
    searchState.status = docs.status;
    paintSearchStatus();
    paintSearchSourceNote();
    if (docs.status.folder.state === "loading" || ["starting", "indexing"].includes(docs.status.meaning.state)) {
      void refreshSearchStatus();
    }
  }
  searchState.docs = docs ? docs.hits.slice() : [];
  searchState.total = docs ? docs.total : 0;
  searchState.nextOffset = docs ? docs.offset + docs.hits.length + docs.dropped : 0;
  if (query !== searchState.renderedQuery) {
    setSearchActive(-1, false);
    searchResultsEl.scrollTop = 0;
  }
  searchState.renderedQuery = query;
  renderSearchResults(before);
  const n = searchState.navHits.length + searchState.total;
  const ms = Math.round(performance.now() - started);
  searchCountEl.textContent = (n ? n + (n === 1 ? " result" : " results") + " · " : "") + ms + " ms";
  searchCountEl.classList.remove("is-empty");
  if (compact) animateSearchSize(compact, searchResultsSize);
  void loadSearchRecords("conversations", request, gen, ms);
  void loadSearchRecords("companyMemory", request, gen, ms);
  void loadSearchRecords("calls", request, gen, ms);
  if (searchState.openWhenReady) {
    searchState.openWhenReady = false;
    void activateSearchHit(searchState.active);
  }
}

async function loadSearchRecords(section, request, generation, firstResultsMs) {
  const memory = section === "companyMemory";
  const command = memory ? "search_company_memory" : "search_conversations";
  const response = section === "calls"
    ? await Bridge.invoke("call_history_search", {query:request.query, company:null}).catch(() => ({ unavailable: true }))
    : await Bridge.invoke(command, { request, generation }).catch(() => memory ? false : null);
  if (response === null || response === undefined || generation !== searchState.gen || !searchState.open) return;
  searchState[section] = response || null;
  if (memory) {
    searchState.memoryUnavailable = response === false;
    if (!response?.hits?.some((hit) => hit.source_id === searchState.memoryDetail?.sourceId)) searchState.memoryDetail = null;
  }
  const scroll = searchResultsEl.scrollTop;
  renderSearchRecords();
  searchResultsEl.scrollTop = scroll;
  const results = searchState.total + searchState.navHits.length + searchState.savedViews.length + searchState.items.length - searchState.primaryCount;
  searchCountEl.textContent = (results ? results + (results === 1 ? " result" : " results") + " · " : "") + firstResultsMs + " ms";
  const meaning = response?.status?.meaning.state;
  if (response?.status?.folder.state === "loading" || (request.super_finder && ["starting", "indexing"].includes(meaning))) {
    const timer = memory ? "companyMemoryTimer" : "conversationTimer";
    searchState[timer] = setTimeout(() => loadSearchRecords(section, request, generation, firstResultsMs), 1000);
  }
}

/// The next page of documents, when the end of the list comes into view.
function watchSearchTail() {
  if (searchState.more) {
    searchState.more.disconnect();
    searchState.more = null;
  }
  const tail = el("srch-tail");
  if (!tail || !tail.classList.contains("srch-loading")) return;
  searchState.more = new IntersectionObserver(
    async (entries) => {
      if (!entries.some((e) => e.isIntersecting)) return;
      searchState.more.disconnect();
      searchState.more = null;
      // The dot breathes only while a page is on its way: an idle tail below the fold animates
      // nothing (and an endless animation would never let the palette count as settled).
      tail.classList.add("is-fetching");
      const gen = searchState.gen;
      const resp = searchState.resp;
      const request = {
        query: searchInputEl.value.trim(),
        super_finder: resp.requested.super_finder,
        strict: resp.requested.strict,
        offset: searchState.nextOffset,
        limit: SEARCH_PAGE,
      };
      const sourceIds = searchState.sourceSelection === null ? null : [...searchState.sourceSelection];
      let next = null;
      try {
        next = await Bridge.invoke("search_documents", { request, generation: gen, sourceIds });
      } catch (_e) {
        next = null;
      }
      if (gen !== searchState.gen || !searchState.open) return;
      if (!next) {
        // Said where the list stops, rather than a "Loading more…" that never arrives.
        tail.className = "srch-end";
        tail.textContent = "More documents could not be loaded.";
        return;
      }
      // A page ranked by another index generation would repeat some documents and skip
      // others: the list starts again from that generation's first page instead.
      if (next.status && next.status.generation !== searchState.sourceGen) {
        runSearch(true);
        return;
      }
      // A page whose results all left the folder still moves on; an empty page ends the list.
      searchState.nextOffset = next.hits.length || next.dropped ? request.offset + next.hits.length + next.dropped : searchState.total;
      searchState.resp = next;
      if (!searchState.docs.length && !next.hits.length && searchState.nextOffset >= searchState.total) {
        // Every result had left the folder: the list is empty after all, and says so.
        renderSearchResults(null);
        return;
      }
      const old = el("srch-tail");
      const prevKey = searchState.items[searchState.active]?.key;
      searchState.items.length = searchState.primaryCount;
      const frag = document.createDocumentFragment();
      next.hits.forEach((hit, i) => {
        const row = searchDocRow(hit, next);
        row.classList.add("is-new");
        row.style.animationDelay = i * 28 + "ms";
        frag.appendChild(row);
        searchState.docs.push(hit);
      });
      frag.appendChild(searchTail());
      if (old) old.replaceWith(frag);
      else searchResultsEl.insertBefore(frag, searchState.recordNodes[0] || null);
      searchState.primaryCount = searchState.items.length;
      renderSearchRecords(prevKey);
      watchSearchTail();
    },
    { root: searchResultsEl, rootMargin: "0px 0px 80px 0px" }
  );
  searchState.more.observe(tail);
}

async function openSearchDocument(index) {
  const it = searchState.items[index];
  if (!it || it.kind !== "doc") return;
  try {
    await Bridge.invoke("open_search_document", { sourceId: it.hit.source_id });
    closeSearch();
  } catch (e) {
    // Said on the row, where he was looking; the palette stays open so he can search again.
    const where = it.node.querySelector(".srch-where");
    if (where) where.textContent = String((e && e.message) || e || "That document could not be opened.");
  }
}

async function activateSearchHit(index) {
  const it = searchState.items[index];
  if (!it || searchState.renderedQuery !== searchInputEl.value.trim()) return;
  if (it.kind === "call") {
    if (it.generation !== searchState.gen) return;
    const from = window.RichNavRail.page, focus = document.activeElement;
    closeSearch();
    window.RichCallFiling.openSearchHit(it.hit, from === "brief" ? null : () => {
      window.RichNavRail.showPage(from);
      if (focus === searchInputEl) inputEl.focus({ preventScroll:true });
    });
    return;
  }
  if (it.kind === "saved-view") {
    const generation = searchState.gen;
    if (it.generation !== generation) return;
    try {
      await Bridge.invoke("richdesktop_open_view", { id: it.hit.id });
      if (generation === searchState.gen && searchState.open) closeSearch();
    } catch {
      if (generation === searchState.gen && searchState.open) {
        const note = it.node.querySelector(".result-meta");
        if (note) note.textContent = "This saved view could not open.";
      }
    }
    return;
  }
  if (it.kind === "doc") {
    openSearchDocument(index);
    return;
  }
  if (it.kind === "memory") {
    const generation = searchState.gen;
    if (it.generation !== generation) return;
    const detail = await Bridge.invoke("resolve_search_memory", { sourceId: it.hit.source_id }).catch(() => null);
    if (generation !== searchState.gen || !searchState.open) return;
    if (!detail) {
      it.node.querySelector(".srch-where").textContent = "This record changed since you searched.";
      return;
    }
    searchState.memoryDetail = { ...detail, sourceId: it.hit.source_id };
    const scroll = searchResultsEl.scrollTop;
    renderSearchRecords();
    searchResultsEl.scrollTop = scroll;
    return;
  }
  const messageSource = it.kind === "message" ? it.hit.source_id : it.hit.message_source_id;
  if (messageSource) {
    const generation = searchState.gen;
    if (it.generation !== generation) return;
    const anchor = await Bridge.invoke("resolve_search_message", { sourceId: messageSource }).catch(() => null);
    if (generation !== searchState.gen || !searchState.open) return;
    if (!anchor) {
      const note = it.node.querySelector(".srch-where, .result-excerpt");
      if (note) note.textContent = "This message changed since you searched.";
      return;
    }
    closeSearch();
    await openMessageAnchor(anchor);
    return;
  }
  const hit = it.hit;
  closeSearch();
  if (hit.kind === "entity" && hit.entity_id) {
    showEntityView(hit.entity_id, "overview");
    return;
  }
  if (hit.thread_id) await openThread(hit.thread_id);
}

async function openMessageAnchor(anchor) {
  const opening = openThread(anchor.thread_id);
  const ticket = navTicket;
  await opening;
  if (ticket === navTicket && activeThreadId === anchor.thread_id) {
    pendingSearchAnchor = { ...anchor, ticket };
    scheduleRender();
  }
}

// A question from RichBrief has a single destination before the first
// character leaves the list. No files or unsubmitted drafts travel with it.

window.RichBriefAsk = async (company, text, query, coverage, current) => {
  if (!current() || !entityOf(company) || !text || foldingAttachments) throw Error();
  const started = Date.now(), ticket = navTicket;
  if (voiceMode) await exitVoiceMode();
  if (!current() || ticket !== navTicket) throw Error();
  const thread = await Bridge.invoke("create_thread_in", { entityId: company, title: "RichBrief" });
  if (!current() || ticket !== navTicket) throw Error();
  const [, scope] = await Promise.all([refreshNavigation(), Bridge.invoke("thread_scope", {threadId:thread})]);
  if (!current() || ticket !== navTicket) throw Error();
  if (!thread || threadRow(thread)?.entity_id !== company || foldingAttachments ||
      scope?.thread_id !== thread || scope.entity_id !== company || !entityOf(company)) throw Error();
  const question = { company, thread, query, coverage, started, pending:true };
  for (const [id, q] of callQuestions) {
    if (!q.pending && callQuestions.size >= 32) callQuestions.delete(id);
  }
  callQuestions.set(thread, question);
  const opening = openThread(thread);
  // The former new-chat draft is now stashed by openThread. Sending it
  // here would start a second thread in its original company.
  if (window.RichBriefThread() === thread) draftEntityId = null;
  // openThread binds the destination synchronously. The durable inbox
  // accepts typed text while the saved timeline is opening.
  if (window.RichBriefThread() !== thread || threadRow(thread)?.entity_id !== company ||
      sendBlockedReason || draftEntityId) {
    callQuestions.delete(thread);
    throw Error();
  }
  try {
    await Promise.all([opening, send(text)]);
  } finally {
    if (!question.turn) callQuestions.delete(thread);
    renderWaitBand();
    paintCallCoverage();
  }
};

function callQuestionStatus(payload) {
  const q = callQuestions.get(payload.threadId);
  if (!q || !q.pending) return;
  if (threadRow(q.thread)?.entity_id !== q.company) {
    callQuestions.delete(q.thread);
    return;
  }
  if (q.turn && q.turn !== payload.turnId && q.turn !== payload.supersedesTurnId) return;
  q.turn = payload.turnId;
  if (payload.answered || !["working", "recovering", "queued"].includes(payload.status)) {
    q.pending = false;
    q.answered = payload.answered || payload.status === "completed";
    q.query = "";
    if (q.thread === activeThreadId) paintCallCoverage();
  }
}

function currentCallQuestion() {
  const q = callQuestions.get(activeThreadId);
  return q && threadRow(q.thread)?.entity_id === q.company &&
    ["conversation","opening"].includes(mainView) ? q : null;
}

// Keep the counted line with its own turn. A later reply in this thread
// did not necessarily search those calls. Never pin it under a later turn.
function paintCallCoverage() {
  const q = currentCallQuestion();
  const prior = messagesEl.querySelector(".cc-coverage");
  const turn = q?.answered && q.turn && messagesEl.querySelector('.tl-turn[data-turn-id="' + CSS.escape(q.turn) + '"]');
  const body = turn && [...turn.querySelectorAll(".tl-rich .tl-prose")].at(-1);
  if (!body) { prior?.remove(); return; }
  const line = prior || document.createElement("p");
  line.className = "cc-coverage rb-cov";
  line.textContent = window.RichMeetingNotes?.recording?.() ? q.coverage.counts : q.coverage.full;
  const records = body.querySelector(":scope > .rb-dated");
  if (records) records.insertBefore(line, records.querySelector(":scope > .rb-more"));
  else body.append(line);
}

function offerCallList(band, now) {
  const q = currentCallQuestion();
  const compact = q?.pending && !["quiet","recovering"].includes(band.dataset.tone) &&
    !band.querySelector(".wait-pace:not([hidden])");
  band.classList.toggle("cc-pending", !!compact);
  let status = band.querySelector(".tl-duration");
  if (compact) {
    if (!status) {
      status = document.createElement("div");
      status.className = "tl-duration";
      status.dataset.tone = "active";
      status.innerHTML = '<div class="tl-duration-btn tl-duration-btn--static"><span class="tl-duration-label"></span><span class="tl-pulse" data-contrast-role="indicator" aria-hidden="true"></span></div><span class="tl-rule"></span>';
      band.prepend(status);
    }
    const company = !window.RichMeetingNotes?.recording?.() && entityLabel(q.company);
    status.querySelector(".tl-duration-label").textContent = company ? "Searching " + company + "’s calls" :
      "Rich is working on your meeting question";
  } else status?.remove();
  const prior = band.querySelector(".rb-late");
  if (!q?.pending || now - q.started < 20000) {
    prior?.remove();
    return;
  }
  if (prior?.dataset.thread === q.thread) return;
  prior?.remove();
  const late = document.createElement("p");
  late.className = "rb-late";
  late.dataset.thread = q.thread;
  late.textContent = "Still waiting. ";
  const button = document.createElement("button");
  button.dataset.thread = q.thread;
  button.type = "button";
  button.className = "rb-link cc-open-related";
  button.textContent = "Open the call list";
  button.onclick = () => {
    if (q === currentCallQuestion() && q.pending) {
      window.RichCallFiling.openRelated(q.company, window.RichMeetingNotes?.recording?.() ? "" : q.query);
    }
  };
  late.append(button);
  band.append(late);
}

window.RichBriefThread = () => ["opening","conversation"].includes(mainView) ? activeThreadId : null;
window.RichBriefRecordingChat = () => {
  if (homeIsUp() || window.RichNavRail.page !== "chats") return null;
  const company = launchCreating?.entityId || (mainView === "entity" && draftEntityId);
  if (company) return { company, thread: null };
  const thread = window.RichBriefThread();
  return thread ? { company: threadRow(thread)?.entity_id || "", thread } : null;
};
window.RichBriefThreadTitle = thread => threadRow(thread)?.display_title || "Conversation";
window.RichBriefCompany = thread => entityLabel(threadRow(thread)?.entity_id);
var meetingConversation, lastMeetingAsk;
window.RichBriefOpenThread = async thread => {
  if (isNarrow()) setRailOpenInstantly(false);
  const ticket = navTicket;
  if (!threadRow(thread)) await refreshNavigation();
  if (ticket !== navTicket || !threadRow(thread)) throw Error("This conversation is unavailable.");
  await openThread(thread);
};
// Keep the handoff local to the button that started it. Navigation, another
// request or switching companies must never redirect a delayed OAuth result.
window.RichBriefCalendarReturn = (thread, request) => {
  const ticket = navTicket, model = timelineModel, turns = model.turns.size;
  const entity = activeContext?.entity_id;
  const current = () => request && thread && thread === window.RichBriefThread() && !draftEntityId &&
    ticket === navTicket && entity === activeContext?.entity_id && model === timelineModel &&
    turns === model.turns.size && !anyLiveTurn() && !sendBlockedReason;
  return canEdit => {
    if (!current()) return;
    window.RichNavRail.showPage("chats");
    if (!current()) return;
    const access = canEdit ? "changes require separate approval" : "read only";
    // This is a button result. It carries neither account details nor consent.
    void send("RichBrief connected the calendar (" + access + "). Continue the calendar request from this conversation. " +
      "Connecting is not approval to send invitations or change events. Do not repeat completed steps." + " [" + request + "]",
      { pressed: "Open RichBrief settings" });
  };
};
window.RichBriefPrepare = (thread, text) => {
  if (thread !== window.RichBriefThread()) return;
  if (inputEl.value.trim()) throw Error("Finish your current message first.");
  inputEl.value = text;
  inputEl.dispatchEvent(new Event("input", {bubbles:true}));
  inputEl.focus();
};

/// A SENTENCE A TOOL'S PAGE OFFERS (`tool-pages.js`, round 177.1) goes to the message box, and nothing
/// is sent. Left as it was put, it gives way to the next one; the person's own words never do, and then
/// this answers false. With no chat open, the question which company a new chat is for comes first, as
/// for Talk to Rich (`enterVoiceMode`).
let offeredWords = null;
/// The sentence that waits for "Which company is this copy of Rich for?" to be answered.
let wordsAwaitCompany = null;
const boxIsFree = () => !inputEl.value.trim() || inputEl.value === offeredWords;
function putOffered(text) {
  if (!boxIsFree()) return window.RichSettings?.toast?.("Finish the message in your message box first.");
  offeredWords = text;
  inputEl.value = text;
  inputEl.dispatchEvent(new Event("input", { bubbles: true }));
  inputEl.focus();
  inputEl.setSelectionRange(text.length, text.length);
}
function putAwaited() {
  const text = wordsAwaitCompany;
  wordsAwaitCompany = null;
  if (text && !sendBlockedReason) putOffered(text);
}
window.RichOfferWords = (text) => {
  if (!boxIsFree()) return false;
  leaveRailPage();
  // While Talk to Rich listens, its panel stands where the message box is.
  if (voiceMode || voiceOpening) void exitVoiceMode();
  if (!sendBlockedReason && (activeThreadId || draftEntityId || launchCreating)) putOffered(text);
  else if ((entityChoice && !entityChoice.chosen) || !navTree.groups.length) {
    wordsAwaitCompany = text;
    requireCompanyChoice();
  } else openEntityPicker((id) => {
    showEntityView(id, "new");
    putOffered(text);
  });
  return true;
};
function paintMeetingScope() {
  if (deferWhilePressed(el("meeting-scope"), paintMeetingScope)) return;
  paintCallCoverage();
  if (currentCallQuestion()?.pending && waitBandEl?.isConnected) offerCallList(waitBandEl, Date.now());
  window.RichMeetingNotes?.refreshChecks?.();
  const line = el("meeting-scope");
  if (!line) return;
  const c = meetingConversation;
  line.hidden = !c || c.thread !== activeThreadId || threadRow(c.thread)?.entity_id !== c.entity ||
    !["conversation", "opening"].includes(mainView);
  if (line.hidden) return;
  line.firstElementChild.textContent = (c.title || "Current meeting") + " · " + entityLabel(c.entity) + " · Typed answers stay silent.";
  const tip = line.lastElementChild;
  try { tip.hidden = localStorage.getItem("richbrief-sharing-tip") === "seen"; } catch (_) { tip.hidden = false; }
  tip.querySelector("button").onclick = () => {
    tip.hidden = true;
    try { localStorage.setItem("richbrief-sharing-tip", "seen"); } catch (_) {}
    inputEl.focus();
  };
}
window.RichMeetingScope = async state => {
  const c = meetingConversation = state.conversation;
  paintMeetingScope();
  if (!c?.ask || c.ask === lastMeetingAsk) return;
  lastMeetingAsk = c.ask;
  const ticket = navTicket;
  if (!threadRow(c.thread)) await refreshNavigation();
  if (ticket !== navTicket || meetingConversation?.ask !== c.ask || threadRow(c.thread)?.entity_id !== c.entity) return;
  if (voiceMode) await exitVoiceMode();
  if (ticket !== navTicket || meetingConversation?.ask !== c.ask) return;
  closeNewChatMenu();
  if (isNarrow()) setRailOpenInstantly(false);
  window.RichOutput?.close({keepFocus:true});
  const opening = mainView === "conversation" && activeThreadId === c.thread ? null : openThread(c.thread);
  const focus = () => {
    if (activeThreadId === c.thread && meetingConversation?.thread === c.thread) {
      paintMeetingScope();
      inputEl.focus();
    }
  };
  focus();
  await opening;
  if (document.activeElement === document.body) focus();
  await Bridge.invoke("meeting_answer", {answer:"opened", startedAt:c.ask});
};

window.RichOpenMeetingNotes = async ({ thread, turn }) => {
  const ticket = navTicket;
  if (!threadRow(thread)) await refreshNavigation();
  if (ticket !== navTicket || window.RichNavRail.page !== "brief") return;
  if (!threadRow(thread)) throw new Error("The meeting’s chat is unavailable.");
  await openMessageAnchor({ thread_id: thread, turn_id: turn, message_id: null });
};

function invalidateSearch() {
  const generation = ++searchState.gen;
  void Bridge.invoke("cancel_search_documents", { generation }).catch(() => {});
}

searchInputEl.addEventListener("input", () => {
  clearTimeout(searchState.timer);
  searchState.openWhenReady = false;
  if (searchInputEl.value.trim() !== searchState.renderedQuery) setSearchActive(-1, false);
  searchState.scopeNotice = "";
  paintSearchCoverage();
  invalidateSearch();
  if (searchInputEl.value.trim()) searchState.timer = setTimeout(() => runSearch(false), 120);
  else void runSearch(false);
});

for (const box of [searchSuperEl, searchStrictEl]) {
  box.addEventListener("change", () => {
    // The query, the other box and the scope stay as they are; the search reruns at once.
    clearTimeout(searchState.timer);
    paintSearchStatus();
    runSearch(true);
  });
}

searchInputEl.addEventListener("keydown", (e) => {
  const query = searchInputEl.value.trim();
  const current = query === searchState.renderedQuery;
  const n = current ? searchState.items.length : 0;
  if (e.key === "ArrowDown") {
    e.preventDefault();
    if (n) setSearchActive((searchState.active + 1) % n, true);
  } else if (e.key === "ArrowUp") {
    e.preventDefault();
    if (n) setSearchActive((searchState.active - 1 + n) % n, true);
  } else if (e.key === "Enter") {
    e.preventDefault();
    if (current) activateSearchHit(Math.max(0, searchState.active));
    else if (query) searchState.openWhenReady = true;
  }
});

searchResultsEl.addEventListener("keydown", (e) => {
  if (e.key === "Enter" && searchState.active >= 0 && !e.target.closest(".srch-open-btn")) {
    e.preventDefault();
    activateSearchHit(searchState.active);
  }
});

searchOverlayEl.addEventListener("click", (e) => {
  if (e.target === searchOverlayEl) closeSearch();
});

// ---------------------------------------------------------------------------------------
// Rail width, collapse and responsive behavior (§2.1, §20)
//
// Bounds are UX §2.1's: 300px default, 224px minimum, 420px maximum. They are enforced in
// RUST as well (nav.rs `clamp_width`) and `set_sidebar_width` returns the value the store
// ACCEPTED, so the rendered width and the durable file cannot disagree.
// ---------------------------------------------------------------------------------------
const RAIL_MIN = 224;
const RAIL_MAX = 420;
const RAIL_DEFAULT = 300;
const BREAK_WIDE = 1180; // §20: sidebar persistent at and above this
const BREAK_NARROW = 820; // §20: below this, one visible pane at a time

let railWidth = RAIL_DEFAULT;
let railOpen = true;
let widthCommitTimer = null;

function isNarrow() {
  return window.innerWidth < BREAK_NARROW;
}
function isWide() {
  return window.innerWidth >= BREAK_WIDE;
}

function applyRailWidth(px) {
  railWidth = Math.max(RAIL_MIN, Math.min(RAIL_MAX, Math.round(px)));
  document.documentElement.style.setProperty("--rail-width", railWidth + "px");
  railResizerEl.setAttribute("aria-valuenow", String(railWidth));
}

function commitRailWidth() {
  if (widthCommitTimer) clearTimeout(widthCommitTimer);
  widthCommitTimer = setTimeout(async () => {
    const accepted = await invokeQuiet("set_sidebar_width", { width: railWidth });
    if (typeof accepted === "number") applyRailWidth(accepted);
  }, 150);
}

// THE SIDEBAR TOGGLES AT EVERY WIDTH (output side-panel PRD §8). The CEO, after round 17:
// "we also need to give the user the option to toggle the left sidebar". Until then §20's
// reading held — "at 1180px and wider the sidebar is persistent, so there is nothing to
// toggle" — and the button was hidden there and the rail forced open. Now the button is always
// in the conversation's header, ⌘⇧S does what a click does, and the choice is durable.
//
// WHAT IS DURABLE IS THE DOCKED CHOICE, made at 820px and wider. Below 820px the rail is a
// drawer over the conversation that closes by itself whenever a thread is picked, so writing
// its open/closed state would let a drawer's auto-close decide that the sidebar is away the
// next time the window is wide. So the drawer writes nothing, and leaving the drawer width
// puts the docked choice back (`applyBreakpoint`). `sidebarHiddenPref` is that choice:
// `nav.rs` `sidebar_collapsed`, mirrored into localStorage for the first paint (theme-boot.js
// `RichSidebarBoot`), and the <html> `data-sidebar` attribute the stylesheet reads before
// main.js has run.
let sidebarHiddenPref = false;
let lastBreakpointNarrow = null;

function setRailOpen(open) {
  // "+ New chat or company" hangs from the rail or, with the rail away, from this toggle; the
  // menu does not outlive the move of the thing it hangs from.
  if (open !== railOpen) closeNewChatMenu();
  railOpen = open;
  const narrow = isNarrow();
  document.body.classList.toggle("rail-closed", !open);
  if (open) document.documentElement.removeAttribute("data-sidebar");
  else document.documentElement.setAttribute("data-sidebar", "hidden");
  const label = open ? "Hide the sidebar" : "Show the sidebar";
  railToggleBtn.setAttribute("aria-expanded", String(open));
  railToggleBtn.setAttribute("aria-label", label);
  railToggleBtn.title = label + " (⌘⇧S)";
  railScrimEl.hidden = !(open && narrow);
  railEl.setAttribute("aria-hidden", String(!open));
  // Nothing of the rail stays focused once the rail has gone away: focus goes to the way back,
  // the toggle.
  if (!open) {
    if (railEl.contains(document.activeElement)) railToggleBtn.focus();
  }
  if (!narrow && sidebarHiddenPref !== !open) {
    sidebarHiddenPref = !open;
    if (window.RichSidebarBoot) window.RichSidebarBoot.mirror(sidebarHiddenPref);
    invokeQuiet("set_sidebar_collapsed", { collapsed: sidebarHiddenPref });
  }
}

/// A state applied rather than chosen — launch, or the docked choice coming back when the
/// window widens past the drawer — is applied without the slide.
function setRailOpenInstantly(open) {
  document.body.classList.add("rail-instant");
  setRailOpen(open);
  requestAnimationFrame(() => requestAnimationFrame(() => document.body.classList.remove("rail-instant")));
}

function toggleSidebar() {
  setRailOpen(!railOpen);
}

function applyBreakpoint() {
  const wide = isWide();
  const narrow = isNarrow();
  document.body.classList.toggle("bp-wide", wide);
  document.body.classList.toggle("bp-mid", !wide && !narrow);
  document.body.classList.toggle("bp-narrow", narrow);
  railDrawerCloseBtn.hidden = !narrow;
  // Out of the drawer width, the docked choice is the sidebar's state again.
  if (lastBreakpointNarrow === true && !narrow && railOpen === sidebarHiddenPref) {
    setRailOpenInstantly(!sidebarHiddenPref);
  }
  // AppKit can deliver the resize after the Ask event. An open docked
  // sidebar must not turn into a drawer over the meeting's composer.
  if (narrow && lastBreakpointNarrow === false && meetingConversation?.thread === activeThreadId && activeThreadId) {
    setRailOpenInstantly(false);
  }
  lastBreakpointNarrow = narrow;
  railScrimEl.hidden = !(railOpen && narrow);
  railEl.setAttribute("aria-hidden", String(!railOpen));
  // The Output panel docks at 1180px and wider and overlays with a scrim below it (§6.1).
  if (window.RichOutput) window.RichOutput.syncScrim();
}

railResizerEl.addEventListener("pointerdown", (e) => {
  e.preventDefault();
  railResizerEl.setPointerCapture(e.pointerId);
  const startX = e.clientX;
  const startW = railWidth;
  const onMove = (ev) => applyRailWidth(startW + (ev.clientX - startX));
  const onUp = (ev) => {
    railResizerEl.releasePointerCapture(ev.pointerId);
    railResizerEl.removeEventListener("pointermove", onMove);
    railResizerEl.removeEventListener("pointerup", onUp);
    commitRailWidth();
  };
  railResizerEl.addEventListener("pointermove", onMove);
  railResizerEl.addEventListener("pointerup", onUp);
});

// §18: "All functions work by keyboard" — including dragging a divider.
railResizerEl.addEventListener("keydown", (e) => {
  const step = e.shiftKey ? 48 : 16;
  if (e.key === "ArrowLeft") applyRailWidth(railWidth - step);
  else if (e.key === "ArrowRight") applyRailWidth(railWidth + step);
  else if (e.key === "Home") applyRailWidth(RAIL_MIN);
  else if (e.key === "End") applyRailWidth(RAIL_MAX);
  else return;
  e.preventDefault();
  commitRailWidth();
});

railToggleBtn.addEventListener("click", toggleSidebar);
railDrawerCloseBtn.addEventListener("click", () => setRailOpen(false));
railScrimEl.addEventListener("click", () => setRailOpen(false));
window.addEventListener("resize", applyBreakpoint);

// ---------------------------------------------------------------------------------------
// THE CORRECTION DESK — §7 "ask, never infer", made clickable
//
// `ceo-decisions.md` §7 governs both families absolutely: *"Nothing is ever learned
// silently."* The Rust side has enforced that since 2026-08-29 (`correction.rs`) and
// 2026-08-30 (`staging.rs`) — `confirm` is the only path to a write in either desk, and
// there is no argument a caller could pass to skip the ask. Fourteen Tauri commands
// implement it and, until this file changed, `app/ui/` invoked none of them: RICH-TODOs
// row 5b, and `loro-writer.md`'s own words — *"nothing in `app/ui/` renders it, so the CEO
// cannot yet click it."*
//
// THIS LAYER DECIDES NOTHING. Every sentence of judgement on this surface comes from the
// backend: the loro preview is the WRITER'S own `--dry-run` bytes (`correction.rs:366-369`
// — "a preview generated by anything other than the writer would be a description of a
// write rather than the write"), the spoken prompt is `staging.rs`'s `prompt_for`, and
// every refusal is relayed verbatim. What this file adds is the three buttons §7 names and
// an honest account of which of the two desks is actually running.
//
// WHAT IS DELIBERATELY NOT HERE: a form for composing a correction.
// `loro_propose_correction` is mocked and reachable, and nothing on this surface calls it —
// nothing SHOULD. Since 2026-08-30 the proposals arrive on their own: `belief.rs` files one
// when the CEO says a record is wrong, inside `Spine::submit_prompt`, and this surface hears
// about it on `rich://loro-proposed`. The CEO corrects loro by TALKING, not by filling in a
// form.
// `loro-structure.md` is explicit about why — the pane's job is *inspection*, its primary
// action is "this is wrong", *"which opens a conversation, not a form"*, and *"a browsable,
// editable database invites the CEO to become a librarian"*. Detection (something noticing
// a correction and filing a proposal) is named as unbuilt in `correction.rs`'s module doc,
// and inventing a compose box here would be building the librarian instead of the desk.
// ---------------------------------------------------------------------------------------

const correctionsOverlayEl = el("corrections-overlay");
const correctionsNoticeEl = el("corrections-notice");
const correctionsBtn = el("nav-corrections");
const correctionsCountEl = el("nav-corrections-count");

/// The two desks, each with its own commands. A single map rather than two code paths,
/// because §7's state machine is the same in both and a second copy of it would be the
/// place they drift.
const DESKS = {
  loro: {
    available: "loro_available",
    pending: "loro_pending_corrections",
    suppressed: "loro_suppressed_records",
    confirm: "loro_confirm_correction",
    decline: "loro_decline_correction",
    unsuppress: "loro_unsuppress_record",
  },
  spoken: {
    available: "spoken_corrections_available",
    pending: "spoken_pending_corrections",
    suppressed: "spoken_suppressed_terms",
    confirm: "spoken_confirm_correction",
    decline: "spoken_decline_correction",
    unsuppress: "spoken_unsuppress_term",
  },
};

/// `available` and `readFailed` are DIFFERENT FACTS and are never collapsed into one.
/// `available: false` is a statement about this install — no corpus, no service — and
/// nobody in this app can change it. `readFailed` is a desk that should be there and did
/// not answer, which is transient and has a retry. Rendering either one as an empty list
/// would say "nothing to correct", which is the one thing neither of them means.
const deskState = {
  loro: { available: null, readFailed: null, pending: [], suppressed: [] },
  spoken: { available: null, readFailed: null, pending: [], suppressed: [] },
};

let deskReturnFocus = null;

/// The party who owns an unavailable desk. Appended to the BACKEND's own sentence rather
/// than replacing it: the backend says what is missing, this says who can do something
/// about it, and neither is guessed by the other.
const DESK_OWNER_LINE =
  " Switching that on is a job for whoever set RichOS up. There is no control for it in here.";

function deskNotice(text, tone) {
  correctionsNoticeEl.textContent = text;
  correctionsNoticeEl.classList.toggle("desk-notice--attention", tone === "attention");
  correctionsNoticeEl.hidden = !text;
}

/// Read one desk. THREE reads, and a refusal from any of them is kept rather than logged —
/// `affordances.js` enforces that an actionable state renders its control and that a
/// refusal never dies in a console, and this surface is in its scope.
async function refreshDeskFamily(family) {
  const cmd = DESKS[family];
  const st = deskState[family];
  st.readFailed = null;
  try {
    st.available = (await Bridge.invoke(cmd.available)) === true;
  } catch (e) {
    // An unregistered command (an older shell) is indistinguishable from a desk that is
    // not there, and both mean the same thing to the CEO: this half is not running.
    st.available = false;
    st.readFailed = null;
    st.offReason = String(e);
    st.pending = [];
    st.suppressed = [];
    return;
  }
  try {
    st.pending = (await Bridge.invoke(cmd.pending)) || [];
    st.suppressed = (await Bridge.invoke(cmd.suppressed)) || [];
    st.offReason = null;
  } catch (e) {
    st.pending = [];
    st.suppressed = [];
    // The desk said it was there and then refused to answer. If it said it was NOT there,
    // the refusal IS the reason — the backend's own sentence about this install.
    if (st.available) st.readFailed = String(e);
    else st.offReason = String(e);
  }
}

async function refreshDesk() {
  await Promise.all([refreshDeskFamily("loro"), refreshDeskFamily("spoken")]);
  renderDeskCount();
  if (!correctionsOverlayEl.hidden) renderDesk();
}

/// The rail badge. Absent — not zero — when there is nothing waiting: a permanent "0"
/// trains him to stop reading it.
function renderDeskCount() {
  const n = deskState.loro.pending.length + deskState.spoken.pending.length;
  correctionsCountEl.textContent = n ? String(n) : "";
  correctionsCountEl.hidden = n === 0;
}

// ---- rendering -------------------------------------------------------------------------

function deskButton(label, kind) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "desk-btn" + (kind ? " desk-btn--" + kind : "");
  b.textContent = label;
  return b;
}

function deskLine(cls, text) {
  const p = document.createElement("p");
  p.className = cls;
  p.textContent = text;
  return p;
}

/// One loro proposal. The CEO reads three things and then decides: his OWN stated reason,
/// what record it touches, and the exact bytes that would land.
function renderProposalCard(p) {
  const card = document.createElement("article");
  card.className = "desk-card";
  card.dataset.proposalId = p.id;

  // ASKED AGAIN (CEO ruling §96, 2026-09-28: "Ask me again"). RichOS could not read his
  // earlier answer to this one, so it is back in front of him — and it LEADS the card, in the
  // desk's own sentence (`correction.rs` `asked_again_sentence`), because the one thing he
  // needs before reading the rest is that he may already have answered it. Rendered verbatim
  // and never composed here, so this card and the health notice say the same words. Absent
  // on an ordinary proposal: the field is only present when the desk set it.
  if (p.asked_again) card.appendChild(deskLine("desk-card-prompt desk-card-asked-again", p.asked_again));

  const targetRef = p.write && (p.write.recordRef || p.write.record_ref);
  card.appendChild(deskLine("desk-card-target", (p.write ? p.write.op : "") + (targetRef ? " · " + targetRef : "")));
  card.appendChild(deskLine("desk-label", "Because you said:"));
  card.appendChild(deskLine("desk-card-quote", p.why));
  card.appendChild(deskLine("desk-label", "What would be written, exactly:"));

  // A `<pre>`, and the writer's bytes untouched. This is the artefact he is approving.
  const pre = document.createElement("pre");
  pre.className = "desk-preview";
  pre.textContent = p.preview;
  card.appendChild(pre);

  const actions = document.createElement("div");
  actions.className = "desk-card-actions";

  const yes = deskButton("Yes, that's right", "confirm");
  yes.addEventListener("click", () => answerLoro(p.id, "confirm"));
  const notNow = deskButton("Not now");
  notNow.addEventListener("click", () => answerLoro(p.id, "decline"));
  const never = deskButton("Never ask about this record", "never");
  never.addEventListener("click", () => answerLoro(p.id, "permanent"));
  actions.appendChild(yes);
  actions.appendChild(notNow);
  actions.appendChild(never);

  // "What does loro actually believe?" — the answer is a file, and reading is not
  // correcting (`correction.rs:592-595`), so this needs no proposal and no confirmation.
  // Absent for an append: there is no prior record to show, and a button that fetched
  // nothing would be the surface inventing a belief.
  if (targetRef) {
    const showRecord = document.createElement("pre");
    showRecord.className = "desk-record";
    showRecord.hidden = true;
    const show = deskButton("Show me what's on record now", "show");
    show.addEventListener("click", async () => {
      deskNotice("");
      try {
        const out = await Bridge.invoke("loro_show_record", { recordRef: targetRef });
        showRecord.textContent = (out && out.text) || (out && out.file) || "";
        showRecord.hidden = false;
      } catch (e) {
        deskNotice(String(e), "attention");
      }
    });
    actions.appendChild(show);
    card.appendChild(actions);
    card.appendChild(showRecord);
  } else {
    card.appendChild(actions);
  }
  return card;
}

/// One spoken candidate. The ask sentence is `staging.rs`'s, including its
/// "(you corrected this before)" clause — §7 requires a second ask to say so, "or it reads
/// as the system having forgotten", and rebuilding that sentence here is how the two
/// surfaces start asking it differently.
///
/// TWO TRIGGERS FILE INTO THIS DESK AND THEY DO NOT GET THE SAME CARD. `spoken.rs` fires on
/// a sentence he SAID ("It's Kestrel, not Kestral"), so the evidence is a quotation and
/// "Because you said:" is true. `heard.rs` fires on a dictation he SILENTLY EDITED before
/// pressing send — he said nothing at all — so the same heading over the same layout would
/// put words in his mouth, and the evidence he actually needs is the CHANGE: what the
/// recognizer heard, against what he sent. `ask.frame` is what tells them apart
/// (`spoken.rs`'s `Frame`, kebab-cased over the wire), and it is read rather than guessed
/// from the shape of the payload.
function renderCandidateCard(c) {
  const card = document.createElement("article");
  card.className = "desk-card";
  card.dataset.key = c.key;
  const silentEdit = !!(c.ask && c.ask.frame === "silent-edit");
  card.dataset.frame = (c.ask && c.ask.frame) || "";

  card.appendChild(deskLine("desk-card-prompt", c.prompt));
  if (silentEdit) {
    // No quotation, because there is nothing he said. The two lines ARE the evidence, and
    // they are shown in the order they happened: heard first, sent second.
    card.appendChild(deskLine("desk-label", "I heard:"));
    card.appendChild(deskLine("desk-card-quote", (c.ask && c.ask.anchor) || ""));
    card.appendChild(deskLine("desk-label", "You sent:"));
    card.appendChild(deskLine("desk-card-quote", c.utterance));
  } else {
    card.appendChild(deskLine("desk-label", "Because you said:"));
    card.appendChild(deskLine("desk-card-quote", c.utterance));
  }
  if (c.ask) card.appendChild(deskLine("desk-card-pair", c.ask.from + " → " + c.ask.to));
  // EVIDENCE, not a gate (`spoken.rs:374-376`): `anchor` is where the rejected form was
  // found in the recent record. Absent means the pair is still asked and there is simply
  // nothing to quote, so the line is omitted rather than filled in. For a silent edit the
  // anchor IS the heard sentence and is already rendered above, so it is not repeated.
  if (!silentEdit && c.ask && c.ask.anchor) card.appendChild(deskLine("desk-card-anchor", c.ask.anchor));

  const actions = document.createElement("div");
  actions.className = "desk-card-actions";
  const yes = deskButton("Yes, learn it", "confirm");
  yes.addEventListener("click", () => answerSpoken(c.key, "confirm"));
  const notNow = deskButton("Not now");
  notNow.addEventListener("click", () => answerSpoken(c.key, "decline"));
  const never = deskButton("Never ask about this term", "never");
  never.addEventListener("click", () => answerSpoken(c.key, "permanent"));
  actions.appendChild(yes);
  actions.appendChild(notNow);
  actions.appendChild(never);
  card.appendChild(actions);
  return card;
}

/// A permanent decline, and the way back out of it. §7 requires the suppression list to be
/// inspectable "or a term silently refuses to learn with no way to see why" — and a list
/// you can see and cannot clear is only half of that (`correction.rs:583-590`).
function renderSuppressedRow(family, id) {
  const row = document.createElement("div");
  row.className = "desk-suppressed-row";
  row.dataset.key = id;
  const code = document.createElement("code");
  code.className = "desk-suppressed-id";
  code.textContent = id;
  row.appendChild(code);
  const lift = deskButton("Ask about this again", "lift");
  lift.addEventListener("click", () => liftSuppression(family, id));
  row.appendChild(lift);
  return row;
}

function renderDeskFamily(family, render) {
  const st = deskState[family];
  const off = el("desk-" + family + "-off");
  const broke = el("desk-" + family + "-broke");
  const empty = el("desk-" + family + "-empty");
  const list = el("desk-" + family + "-list");
  const supBlock = el("desk-" + family + "-suppressed");
  const supList = el("desk-" + family + "-suppressed-list");

  list.textContent = "";
  supList.textContent = "";

  // NOT THERE. The backend's own sentence about this install, plus who owns it. Never an
  // empty list: "no corpus is configured" and "nothing is waiting on you" are different
  // facts and only one of them is good news.
  off.hidden = st.available !== false;
  if (st.available === false) {
    off.textContent = (st.offReason || "") + DESK_OWNER_LINE;
  }

  // THERE, AND IT DID NOT ANSWER. Transient, and the control that changes it is right here.
  broke.hidden = !st.readFailed;
  if (st.readFailed) el("desk-" + family + "-broke-reason").textContent = st.readFailed;

  const readable = st.available === true && !st.readFailed;
  empty.hidden = !(readable && st.pending.length === 0);
  if (readable) for (const item of st.pending) list.appendChild(render(item));

  // An empty "Never ask again" heading is noise; the block appears the moment there is
  // something under it, which is what a permanent decline puts there.
  supBlock.hidden = !(readable && st.suppressed.length > 0);
  if (readable) for (const id of st.suppressed) supList.appendChild(renderSuppressedRow(family, id));
}

function renderDesk() {
  if (deferWhilePressed(correctionsOverlayEl, renderDesk)) return;
  const button = document.activeElement;
  const row = button.closest?.(".desk-card, .desk-suppressed-row");
  renderDeskFamily("loro", renderProposalCard);
  renderDeskFamily("spoken", renderCandidateCard);
  if (row && !button.isConnected) {
    const id = row.dataset.proposalId || row.dataset.key;
    const again = [...correctionsOverlayEl.querySelectorAll(".desk-card, .desk-suppressed-row")]
      .find(item => item.className === row.className && (item.dataset.proposalId || item.dataset.key) === id);
    [...(again?.querySelectorAll("button") || [])].find(b => b.className === button.className)?.focus({ preventScroll: true });
  }
}

// ---- answering -------------------------------------------------------------------------

/// §7's three outcomes, and the sentence each one earns. A decline is NOT permanent and
/// says so, because a decline is ambiguous — not a record / not now / misclicked — while a
/// repeat is the evidence (`correction.rs:563-565`).
async function answerLoro(id, outcome) {
  deskNotice("");
  try {
    if (outcome === "confirm") {
      const done = await Bridge.invoke("loro_confirm_correction", { id });
      if (done && done.state === "written") {
        deskNotice("Done. That's what I have on record now.");
      } else {
        // He said yes and the write did not land. The desk keeps the reason
        // (`correction.rs:350-353`) precisely so this cannot be silent: a failed write that
        // disappears is indistinguishable from one that never happened.
        deskNotice(
          "I said yes to that and the write didn't land, so nothing changed. Here is exactly what my writer said:\n" +
            ((done && done.failure) || ""),
          "attention"
        );
      }
    } else {
      await Bridge.invoke("loro_decline_correction", { id, permanent: outcome === "permanent" });
      deskNotice(
        outcome === "permanent"
          ? "I won't ask about that record again. It's in the list below if you change your mind."
          : "Left it alone. I'll ask again if it comes up."
      );
    }
  } catch (e) {
    deskNotice(String(e), "attention");
  }
  await refreshDesk();
}

async function answerSpoken(key, outcome) {
  deskNotice("");
  try {
    if (outcome === "confirm") {
      const learned = await Bridge.invoke("spoken_confirm_correction", { key });
      // `changed: false` means the vocabulary already knew the pair, which is a different
      // fact from a refusal, and `staging.rs:141-144` says the CEO is entitled to both.
      deskNotice(
        learned && learned.changed
          ? "Learned. I'll write it that way from now on."
          : "I already had that one, so nothing changed."
      );
    } else {
      await Bridge.invoke("spoken_decline_correction", { key, permanent: outcome === "permanent" });
      deskNotice(
        outcome === "permanent"
          ? "I won't ask about that word again. It's in the list below if you change your mind."
          : "Left it alone. I'll ask again the next time you say it."
      );
    }
  } catch (e) {
    deskNotice(String(e), "attention");
  }
  await refreshDesk();
}

async function liftSuppression(family, id) {
  deskNotice("");
  try {
    await Bridge.invoke(DESKS[family].unsuppress, family === "loro" ? { recordRef: id } : { key: id });
    deskNotice("Back on the table. I'll ask about it if it comes up again.");
  } catch (e) {
    deskNotice(String(e), "attention");
  }
  await refreshDesk();
}

// ---- opening and closing -----------------------------------------------------------------

async function openCorrections() {
  deskReturnFocus = document.activeElement;
  deskNotice("");
  correctionsOverlayEl.hidden = false;
  correctionsBtn.setAttribute("aria-expanded", "true");
  // Rendered from what was already read, then re-read. The panel must never open blank
  // while a command is in flight — an empty desk reads as "nothing to correct".
  renderDesk();
  await refreshDesk();
  renderDesk();
  const first = correctionsOverlayEl.querySelector(".desk-btn, #corrections-close");
  if (first) first.focus();
}

function closeCorrections() {
  correctionsOverlayEl.hidden = true;
  correctionsBtn.setAttribute("aria-expanded", "false");
  if (deskReturnFocus && document.contains(deskReturnFocus)) deskReturnFocus.focus();
  deskReturnFocus = null;
}

correctionsBtn.addEventListener("click", openCorrections);
el("corrections-close").addEventListener("click", closeCorrections);
correctionsOverlayEl.addEventListener("click", (e) => {
  if (e.target === correctionsOverlayEl) closeCorrections();
});
el("desk-loro-retry").addEventListener("click", () => refreshDesk().then(renderDesk));
el("desk-spoken-retry").addEventListener("click", () => refreshDesk().then(renderDesk));

/// The staging trigger fired inside a turn (`staging.rs` -> `TauriCorrectionEmitter`). The
/// question is ALREADY durable on disk before this event exists, so a webview that missed
/// it loses a prompt and never a record — but the badge would otherwise not move until the
/// next open, and an ask nobody can see is an ask that never happened.
Bridge.listen("rich://correction-staged", () => {
  refreshDesk();
});

/// The BELIEF trigger fired inside a turn (`belief.rs` -> `correction.rs` ->
/// `TauriProposalEmitter`). Same contract as the line above and a separate event because
/// the payload is a `Proposal` rather than a `Staged`: the proposal is already durable on
/// the desk's own log before this exists, so a webview that missed it loses a badge move
/// and never a record.
Bridge.listen("rich://loro-proposed", () => {
  refreshDesk();
});

// ---------------------------------------------------------------------------------------
// THE FEEDBACK CHANNEL — `feedback.rs`'s local half, made reachable (RICH-TODOs row 5)
//
// The row read as if nothing existed. At `aa364ed` that was wrong in one direction and
// right in the other: the module was complete — the CEO's wording in constants, the four
// keys, `Rating::invites_report`, the versioned taxonomy, the store, the disclosure, and
// four tests asserting no way off this machine — and `grep -rn feedback app/ui/main.js`
// returned nothing. There was no way for him to reach any of it.
//
// WHEN THIS SURFACE APPEARS, AND WHY THAT IS THE ANSWER
// ----------------------------------------------------
// When he opens it. There is no trigger, no timer, no end-of-session prompt, and no badge.
//
// That is not timidity, it is the module's own measurement: in the reference case all five
// moments of real annoyance were volunteered MID-WORK and unprompted, and none arrived at
// session end. A prompt fired at a moment of RichOS's choosing would have caught none of
// them at the moment they were felt. And the cost of firing one anyway is not zero — a
// prompt that arrives during the work he is annoyed about is one more unprepared task
// handed to him, which is the first term in this feature's own vocabulary. It also teaches
// dismissal, and a fallback he has learned to dismiss catches less than no fallback at all.
//
// What WOULD beat zero is catching what is already being said, mid-work, unprompted — which
// `feedback.rs` names as "a later, larger piece of work" and which this surface does not
// pretend to be. So: reachable when he wants it, and honest about being the fallback half.
//
// THIS LAYER AUTHORS NO WORDING. The question, the four keys, the offer, the disclosure
// heading and every term's sentence come from `feedback_wording` and `feedback_taxonomy`,
// which project `feedback.rs`'s constants. The module holds them in one place so the UI
// cannot paraphrase them; retyping one here would be the paraphrase it exists to prevent.
//
// NOTHING HERE SENDS ANYTHING. There is no transport in this file, and
// `feedback_no_outbound_tests.rs` asserts that of this file rather than trusting this
// sentence.
// ---------------------------------------------------------------------------------------

const feedbackOverlayEl = el("feedback-overlay");
const feedbackNoticeEl = el("feedback-notice");
const feedbackBtn = el("nav-feedback");

/// Everything the surface knows, and each fact kept apart from the others.
///
/// `available: false` is a store that would not open — nobody in this app can change it,
/// and no answer can be kept. `historyFailed` is a store that IS there and refused a read,
/// which is transient and has a retry. An empty `history` is a store that opened and holds
/// nothing. Rendering any of the three as one empty list would say "there is nothing here",
/// which is the one thing only the third of them means.
const feedback = {
  available: null,
  offReason: null,
  historyFailed: null,
  history: [],
  wording: null,
  taxonomy: null,
  /// Where he is in the one answer he is giving right now: "asking" (nothing pressed),
  /// "offered", "choosing", "previewing", "answered". Never persisted — this is a moment,
  /// not a record, and the record is the file.
  phase: "asking",
  key: null,
  selection: null,
  /// The EXACT block he was shown, held verbatim as the backend rendered it. It is sent
  /// back with the approval and checked there, so an approval can never be recorded for
  /// text he did not read.
  shown: null,
};

let feedbackReturnFocus = null;

function feedbackNotice(text, tone) {
  feedbackNoticeEl.textContent = text;
  feedbackNoticeEl.classList.toggle("desk-notice--attention", tone === "attention");
  feedbackNoticeEl.hidden = !text;
}

/// The three outcomes a recorded answer earns, and nothing about any of them promises a
/// destination. The disclosure heading has already told him where it goes; these say what
/// happened, in the same register.
const FEEDBACK_KEPT = "Taken down. It stays on this machine.";
const FEEDBACK_KEPT_WITH_REPORT =
  "Taken down word for word as you read it. It stays on this machine.";
const FEEDBACK_KEPT_WITHOUT_REPORT = "Taken down, with no report attached.";

// ---- reading ----------------------------------------------------------------------------

/// Read the surface. FOUR reads, and a refusal from any of them is kept and rendered rather
/// than logged — `affordances.js` enforces that a refusal never dies in a console.
async function refreshFeedback() {
  feedback.historyFailed = null;
  try {
    feedback.available = (await Bridge.invoke("feedback_available")) === true;
  } catch (e) {
    // An unregistered command (an older shell) and a store that will not open mean the same
    // thing to the CEO: no answer he gives here can be kept.
    feedback.available = false;
    feedback.offReason = String(e);
    feedback.history = [];
    return;
  }
  try {
    // The wording and the vocabulary are read even when the store is shut, so the panel can
    // still say what it would have asked. They are facts about this BUILD, not this file.
    feedback.wording = await Bridge.invoke("feedback_wording");
    feedback.taxonomy = await Bridge.invoke("feedback_taxonomy");
  } catch (e) {
    feedback.wording = null;
    feedback.taxonomy = null;
    feedback.offReason = String(e);
    feedback.available = false;
    feedback.history = [];
    return;
  }
  feedback.history = [];
  try {
    feedback.history = (await Bridge.invoke("feedback_history")) || [];
    feedback.offReason = null;
  } catch (e) {
    // A read that refused is TWO different conditions, and which one it is has already been
    // answered by `feedback_available` above. If the store is shut, this refusal IS the
    // reason — the backend's own sentence about this install, which names who owns it. If
    // the store said it was open, the same refusal is transient and gets a retry instead.
    if (feedback.available) feedback.historyFailed = String(e);
    else feedback.offReason = String(e);
  }
}

// ---- the ask ------------------------------------------------------------------------------

function feedbackButton(label, kind) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "desk-btn" + (kind ? " desk-btn--" + kind : "");
  b.textContent = label;
  return b;
}

/// The four keys, built from the backend's own list. `invitesReport` travels WITH each
/// rating rather than being re-derived from its digit — `Rating::invites_report` is the one
/// place that rule is written down, and a `key === "1" || key === "2"` here would be a
/// second place for it to be written differently.
function renderFeedbackKeys() {
  const zone = el("feedback-keys");
  zone.textContent = "";
  if (!feedback.wording) return;
  const answered = feedback.phase === "answered";
  for (const r of feedback.wording.ratings) {
    // NO KEY IS STYLED AS THE PRIMARY ONE. A filled `3: Good` reads as the selected answer,
    // and the first screenshot of the preview state caught it doing exactly that: the block
    // on screen said `rating: 1` while the Good button sat highlighted above it. There is no
    // recommended answer to this question.
    const b = feedbackButton(r.key + ": " + r.label);
    b.dataset.key = r.key;
    b.disabled = answered;
    b.addEventListener("click", () => answerFeedback(r.key, r.invitesReport === true));
    zone.appendChild(b);
  }
  const d = feedback.wording.dismiss;
  const dismiss = feedbackButton(d.key + ": " + d.label);
  dismiss.dataset.key = d.key;
  dismiss.disabled = answered;
  // A dismissal IS an answer and is recorded as one — `PromptOutcome::Dismissed`. Closing
  // the panel is NOT: he opened it himself, and recording a dismissal because he shut a
  // window he chose to open would put an answer in the file that nobody gave.
  dismiss.addEventListener("click", () => answerFeedback(d.key, false));
  zone.appendChild(dismiss);
}

/// One term type's choices. `single` builds radios (a payload carries exactly one failure
/// class and one occurrence count); the other two build checkboxes over lists.
function renderFeedbackGroup(legend, name, terms, single) {
  const group = document.createElement("fieldset");
  group.className = "feedback-group";
  group.dataset.group = name;
  const cap = document.createElement("legend");
  cap.className = "feedback-group-legend";
  cap.textContent = legend;
  group.appendChild(cap);
  for (const t of terms) {
    const row = document.createElement("label");
    row.className = "feedback-option";
    const input = document.createElement("input");
    input.type = single ? "radio" : "checkbox";
    input.name = name;
    input.value = t.wire;
    input.addEventListener("change", syncFeedbackChoice);
    const text = document.createElement("span");
    // `label` on the closed lists, `sentence` on the two that compose the report — the
    // backend hands over whichever this term type has, and this reads it rather than
    // guessing from the shape.
    text.textContent = t.sentence || t.label;
    row.appendChild(input);
    row.appendChild(text);
    group.appendChild(row);
  }
  return group;
}

function chosen(name) {
  return Array.from(
    el("feedback-choose").querySelectorAll('input[name="' + name + '"]:checked')
  ).map((i) => i.value);
}

/// The selection, in the payload's OWN field names — the same four keys the preview shows
/// him. Nothing is renamed on the way across.
function feedbackSelection() {
  const cls = chosen("failure_class");
  const occ = chosen("occurrences_this_session");
  return {
    failure_class: cls[0] || null,
    occurrences_this_session: occ[0] || null,
    generic_diagnosis: chosen("generic_diagnosis"),
    contributing_condition: chosen("contributing_condition"),
  };
}

/// A report with no diagnosis says nothing, and a payload with no class or count cannot be
/// assembled at all — the backend refuses each of those by name. The button is disabled
/// until the choice is complete rather than offered and then refused: a control that
/// appears and then says no teaches him the surface is unreliable.
function syncFeedbackChoice() {
  const btn = el("feedback-show-preview");
  if (!btn) return;
  const s = feedbackSelection();
  btn.disabled = !(s.failure_class && s.occurrences_this_session && s.generic_diagnosis.length > 0);
}

function renderFeedbackChoose() {
  const zone = el("feedback-choose");
  zone.textContent = "";
  if (!feedback.taxonomy) return;
  const t = feedback.taxonomy;
  zone.appendChild(renderFeedbackGroup("What kind of failure was it?", "failure_class", t.failureClass, true));
  zone.appendChild(renderFeedbackGroup("How many times this session?", "occurrences_this_session", t.occurrences, true));
  zone.appendChild(renderFeedbackGroup("What went wrong", "generic_diagnosis", t.diagnosis, false));
  zone.appendChild(renderFeedbackGroup("What let it happen", "contributing_condition", t.conditions, false));

  const actions = document.createElement("div");
  actions.className = "desk-card-actions";
  const show = feedbackButton("Show me exactly what you'd say", "confirm");
  show.id = "feedback-show-preview";
  show.disabled = true;
  show.addEventListener("click", showFeedbackPreview);
  actions.appendChild(show);
  zone.appendChild(actions);
}

// ---- the history --------------------------------------------------------------------------

function feedbackRatingLabel(outcome) {
  if (!outcome || outcome.kind !== "rated") return null;
  // Matched on the value serde ACTUALLY wrote, which the backend hands over as `wire`.
  // Deriving it here — lower-casing the label and hyphenating it — would be this file
  // guessing at a serialization format, and it would go on working right up until a variant
  // was renamed.
  const found = (feedback.wording ? feedback.wording.ratings : []).find((r) => r.wire === outcome.value);
  return found || null;
}

function renderFeedbackEntry(row) {
  const entry = row.entry || {};
  const card = document.createElement("article");
  card.className = "feedback-entry";
  card.dataset.decision = (entry.report && entry.report.decision) || "not_offered";

  const head = document.createElement("div");
  head.className = "feedback-entry-head";
  const rating = feedbackRatingLabel(entry.outcome);
  const key = document.createElement("span");
  key.className = "feedback-entry-key";
  key.textContent = rating ? rating.key : "0";
  head.appendChild(key);
  const label = document.createElement("span");
  label.className = "feedback-entry-label";
  label.textContent = rating ? rating.label : "Dismissed";
  head.appendChild(label);
  card.appendChild(head);
  card.dataset.rating = rating ? rating.key : "0";

  const decision = entry.report && entry.report.decision;
  if (decision === "declined") {
    const p = document.createElement("p");
    p.className = "feedback-entry-note";
    p.textContent = "You were offered a report and said no.";
    card.appendChild(p);
  } else if (decision === "approved") {
    const p = document.createElement("p");
    p.className = "feedback-entry-note";
    p.textContent = "You approved this report:";
    card.appendChild(p);
    // Re-rendered by the backend from the STORED payload — the same bytes he approved, and
    // the reason the record does not have to keep a second free-text copy of them.
    const pre = document.createElement("pre");
    pre.className = "desk-preview";
    pre.textContent = row.shown || "";
    card.appendChild(pre);
  }
  return card;
}

// ---- rendering the whole panel ------------------------------------------------------------

function renderFeedback() {
  const question = el("feedback-question");
  question.textContent = feedback.wording ? feedback.wording.question : "";

  const off = el("feedback-unavailable");
  const historyOff = el("feedback-history-off");
  const shut = feedback.available === false;
  off.hidden = !shut;
  historyOff.hidden = !shut;
  if (shut) {
    // The backend's own sentence, relayed verbatim. It names who owns the fix; this file
    // adds nothing to it, because this file diagnosed nothing.
    off.textContent = feedback.offReason || "";
    historyOff.textContent = feedback.offReason || "";
  }

  // The four keys are not offered when nothing could be kept. An answer that cannot be
  // recorded is a lost answer, and asking for one anyway is worse than not asking.
  el("feedback-keys").hidden = shut;
  renderFeedbackKeys();

  const offer = el("feedback-offer");
  offer.hidden = shut || !(feedback.phase === "offered");
  const choose = el("feedback-choose");
  choose.hidden = shut || !(feedback.phase === "choosing");
  const preview = el("feedback-preview-block");
  preview.hidden = shut || !(feedback.phase === "previewing");

  const broke = el("feedback-history-broke");
  broke.hidden = shut || !feedback.historyFailed;
  if (feedback.historyFailed) el("feedback-history-broke-reason").textContent = feedback.historyFailed;

  const readable = feedback.available === true && !feedback.historyFailed;
  el("feedback-history-empty").hidden = !(readable && feedback.history.length === 0);
  const list = el("feedback-history-list");
  list.textContent = "";
  if (readable) for (const row of feedback.history) list.appendChild(renderFeedbackEntry(row));
}

// ---- answering ------------------------------------------------------------------------------

/// He pressed one of the four keys.
///
/// `invitesReport` is the backend's answer about THAT rating, carried through untouched.
/// On a `3` or a dismissal the answer is recorded immediately and the offer is never made —
/// `FeedbackEntry::with_report` would refuse a report attached to either, and a surface that
/// offered one anyway would be inviting him into a refusal.
async function answerFeedback(key, invitesReport) {
  feedbackNotice("");
  feedback.key = key;
  if (invitesReport) {
    feedback.phase = "offered";
    el("feedback-offer-text").textContent = feedback.wording.reportOffer;
    const actions = el("feedback-offer-actions");
    actions.textContent = "";
    const yes = feedbackButton("Yes", "confirm");
    yes.id = "feedback-offer-yes";
    yes.addEventListener("click", () => {
      feedback.phase = "choosing";
      renderFeedbackChoose();
      renderFeedback();
      syncFeedbackChoice();
    });
    const no = feedbackButton("No thanks");
    no.id = "feedback-offer-no";
    no.addEventListener("click", () => recordFeedback({ decision: "declined" }, FEEDBACK_KEPT_WITHOUT_REPORT));
    actions.appendChild(yes);
    actions.appendChild(no);
    renderFeedback();
    return;
  }
  await recordFeedback({ decision: "not_offered" }, FEEDBACK_KEPT);
}

/// THE PREVIEW. Nothing is stored by this and nothing is consented to by pressing it — it
/// exists so he reads the report before he is asked to approve it.
///
/// The block he is shown is `full`: the heading and the report as one string, exactly as the
/// backend composed them. The two halves are laid out separately on screen, and `full` is
/// what travels back with the approval, so the composition on screen cannot drift from the
/// bytes that are checked.
async function showFeedbackPreview() {
  feedbackNotice("");
  const selection = feedbackSelection();
  try {
    const rendered = await Bridge.invoke("feedback_preview", { key: feedback.key, selection });
    feedback.selection = selection;
    feedback.shown = rendered.full;
    el("feedback-disclosure-heading").textContent = rendered.heading;
    el("feedback-preview").textContent = rendered.text;
    const actions = el("feedback-preview-actions");
    actions.textContent = "";
    const yes = feedbackButton("Yes, report that", "confirm");
    yes.id = "feedback-approve";
    yes.addEventListener("click", () =>
      recordFeedback(
        { decision: "approved", selection: feedback.selection, shown: feedback.shown },
        FEEDBACK_KEPT_WITH_REPORT
      )
    );
    const no = feedbackButton("No, don't report that", "never");
    no.id = "feedback-refuse";
    // A declined report is not a report: the payload is dropped and nothing about it is
    // recorded — `Disclosure::decline`'s own posture, kept on this side of the bridge too.
    no.addEventListener("click", () => recordFeedback({ decision: "declined" }, FEEDBACK_KEPT_WITHOUT_REPORT));
    actions.appendChild(yes);
    actions.appendChild(no);
    feedback.phase = "previewing";
    renderFeedback();
  } catch (e) {
    feedbackNotice(String(e), "attention");
  }
}

/// One line appended to one file, and that is the whole effect.
async function recordFeedback(report, said) {
  try {
    await Bridge.invoke("feedback_record", { key: feedback.key, report });
    feedback.phase = "answered";
    feedbackNotice(said);
  } catch (e) {
    feedbackNotice(String(e), "attention");
  }
  await refreshFeedback();
  renderFeedback();
}

// ---- opening and closing -----------------------------------------------------------------

async function openFeedback() {
  feedbackReturnFocus = document.activeElement;
  feedbackNotice("");
  // A fresh question every time the panel is opened. The record is the file; the phase is a
  // moment, and carrying the last answer's state back onto the screen would show him a
  // question he has already answered as though it were still open.
  feedback.phase = "asking";
  feedback.key = null;
  feedback.selection = null;
  feedback.shown = null;
  feedbackOverlayEl.hidden = false;
  feedbackBtn.setAttribute("aria-expanded", "true");
  await refreshFeedback();
  renderFeedback();
  const first = feedbackOverlayEl.querySelector(".desk-btn, #feedback-close");
  if (first) first.focus();
}

function closeFeedback() {
  feedbackOverlayEl.hidden = true;
  feedbackBtn.setAttribute("aria-expanded", "false");
  if (feedbackReturnFocus && document.contains(feedbackReturnFocus)) feedbackReturnFocus.focus();
  feedbackReturnFocus = null;
}

feedbackBtn.addEventListener("click", openFeedback);
el("feedback-close").addEventListener("click", closeFeedback);
feedbackOverlayEl.addEventListener("click", (e) => {
  if (e.target === feedbackOverlayEl) closeFeedback();
});
el("feedback-history-retry").addEventListener("click", () => refreshFeedback().then(renderFeedback));

// ---------------------------------------------------------------------------------------
// TECHY MODE (techy-mode design §3.1/§3.3/§3.4) — the opt-in technical view
//
// Phase 1 (richos `48561e4`) routed every non-text agent frame into `rich://machinery` and
// retained it in a per-thread day-sharded journal. **Retention runs ALWAYS and has no
// setting** (§3.2) — that unconditional write is the only reason "show me the technical
// view for a conversation I already had" is possible at all, and the toggle below controls
// RENDERING and nothing else. Turning it off does not stop anything being written; turning
// it on does not reach back before 2026-08-28.
//
// §3.3'S CONSTRAINT, AND HOW IT IS HELD. "With techy mode off the conversation surface is
// byte-identical to today." So: `loadTimeline` calls the same `get_timeline` it always
// did, `renderTechyState(null)` leaves `#techy-state` hidden and empty, `#techy-chip` stays
// `hidden`, and the technical row in `timeline.js` cannot match because a CEO-view item
// carries no `detail`. There is no chip, no chevron and no "show technical details" hint in
// the conversation when the mode is off — a visible affordance IS a change to the default.
//
// FOUR OF THE CEO'S QUESTIONS ARE OPEN (§7 / open-items 1.4) AND NONE OF THEM IS ANSWERED
// HERE. Each is left as a setting somebody chooses:
//
//   §7.1 global default vs per-thread — BOTH exist and both are reversible. The checkbox in
//        Settings is the global switch; the shortcut pins ONE thread and leaves the switch
//        alone; a pinned thread can be handed back with `set_techy_mode(enabled: null)`.
//   §7.2 the raw-payload window — nothing on this surface knows it. An expanded pane shows
//        the payload or says it is no longer kept, and it says so WITHOUT naming a
//        duration: "14 days" in copy would answer the question in copy.
//   §7.3 whether customers can find it — the v1 answer here is §3.3's: a shortcut and one
//        Settings line, and NO conversation-surface affordance while it is off. Saying yes
//        later costs one element; taking calm back once given away costs a lot.
//   §7.4 whether deleting a thread deletes its machinery — no delete-thread command exists
//        and this surface does not add one. Both halves of either answer are primitives
//        already (`MachineryJournal::delete_thread`, `ConfigStore::forget_techy_thread`).
//
// WHAT THIS IS NOT: a cockpit. There is no interrupt, no approve/deny, no re-run anywhere
// below. §5/§9 — techy mode is a window — and R2 business-action governance is deferred to
// V2 by CEO decision for v1 and all 1.x.
//
// ONE LIMIT, NAMED RATHER THAN HIDDEN: this is a RELOAD path, not a live technical stream.
// The `rich://machinery` event carries records the instant they happen, but the calm live
// family (`rich://activity-upserted`) is CEO-shaped by construction, so while a turn is
// running its rows appear WITHOUT their technical half and gain it when the turn ends —
// `loadTimeline` already runs on `rich://turn-completed`. Subscribing to `rich://machinery`
// here would give a live technical stream and would also make "the calm view does not
// subscribe to this event" (STREAMING.md, §3.3's test (a)) a runtime branch instead of a
// structural fact. That trade is not this slice's to make.
// ---------------------------------------------------------------------------------------

const techyChipEl = el("techy-chip");
const techyChipLabelEl = el("techy-chip-label");
const techyStateEl = el("techy-state");
const techyHintEl = el("techy-hint");
const techyScopeEl = el("techy-scope");
const techyScopeTitleEl = el("techy-scope-title");
const techyScopeCompanyEl = el("techy-scope-company");
const techyScopeConfirmEl = el("techy-scope-confirm");
const techyScopeCancelEl = el("techy-scope-cancel");

/// HIS FIRST CHOICE, and the one name for it on this surface. `config.rs` declares the
/// same constant (`TechyScope::PRESELECTED`) for the same reason: *"the first choice
/// should be preselected"* is a rule about a specific option, and two files that each
/// remember which one it was would eventually remember differently.
const TECHY_SCOPE_PRESELECTED = "all-companies";

/// The ACTIVE thread's resolved answer, from `techy_mode`. `null` before the first read and
/// on an unwired bridge — treated as OFF, which is the only safe default: a wrong "on"
/// changes the calm surface, a wrong "off" changes nothing.
let techy = null;

function techyOn() {
  return !!(techy && techy.enabled);
}

/// Read this thread's answer from the backend. Never inferred from the previous thread's:
/// a per-thread override is per thread.
async function refreshTechy(threadId) {
  const ticket = navTicket;
  const mode = await invokeQuiet("techy_mode", { threadId });
  if (ticket !== navTicket || threadId && threadId !== activeThreadId) return;
  techy = mode || null;
  renderTechyChip();
  renderTechySettings();
}

/// §3.3's affordance rule, in one function: the chip exists only while the mode is ON.
function renderTechyChip() {
  renderQuotaWorkStatus();
  const on = techyOn();
  techyChipEl.hidden = !on;
  if (!on) return;
  // WHICH OF THE CEO'S THREE SWITCHES IS HOLDING THIS CONVERSATION ON — so turning it off
  // from here is a predictable act rather than a guess. §7.1 was open when this said "two";
  // his 2026-09-18 answer made it three, and a chip that still named two would tell him the
  // global switch was holding a conversation that a COMPANY pin was actually holding —
  // which is the one fact he needs before deciding where to turn it off.
  //
  // "this company" is not interpolated with the company's name: `#scope-entity` in the
  // crumb a few pixels to the left already names it, and two places printing one name is
  // two places that can disagree on the frame a thread switch is mid-flight.
  techyChipLabelEl.textContent =
    techy.source === "thread"
      ? "Technical view · this conversation"
      : techy.source === "entity"
        ? "Technical view · this company"
        : "Technical view · everywhere";
  techyChipEl.setAttribute(
    "aria-label",
    techy.source === "thread"
      ? "Technical view is on for this conversation. Open its switch in Settings."
      : techy.source === "entity"
        ? "Technical view is on for every conversation in this company. Open its switch in Settings."
        : "Technical view is on for every conversation. Open its switch in Settings."
  );
}

function renderTechySettings() {
  // ONE SWITCH (round 27): the Settings panel's Technical view row, painted from the
  // RESOLVED state (`techyOn()`) by `RichSettings.paint()`. There is one technical view, so
  // there is one answer to "is it on?", and the answer a person means is the one they can
  // SEE: the switch never reads `techy.default` over a conversation pinned off.
  window.RichSettings.paint();
  if (!techyHintEl) return;
  const key = /Mac|iPhone|iPad/.test(navigator.platform || "") ? "\u2318\u21e7T" : "Ctrl+Shift+T";
  // WHICH TIER IS HOLDING IT, in a sentence, because the switch above can no longer carry
  // that in its label. With it off there is no tier to name, so the hint is the shortcut.
  //
  // AND THE SHORTCUT IS DESCRIBED BY WHAT IT DOES, which changed on 2026-09-18: it opens
  // the same three-way question this switch opens. The four sentences below used to promise
  // one conversation ("shows it for one conversation only", "changes just this one"), and
  // that promise was the entire argument for letting ⌘⇧T skip the question the CEO asked
  // for — a sentence we wrote, quoted back as if it were his. A hint that promises a choice
  // cannot be used to justify not offering one.
  //
  // WRITTEN TO SURVIVE BEING SPOKEN, like the sheet's own options: "⌘⇧T asks where to
  // show it" is one complete statement read aloud, with no second clause to hold in mind
  // and nothing that only parses on screen.
  techyHintEl.textContent = !techyOn()
    ? `${key} asks where to show it.`
    : techy.source === "thread"
      ? `On for this conversation. ${key} asks where to change it.`
      : techy.source === "entity"
        ? `On for all conversations in this company. ${key} asks where to change it.`
        : `On for all conversations in all companies. ${key} asks where to change it.`;
}

/// The four states from `get_machinery`, rendered as the three sentences Rust wrote
/// (`src-tauri/src/machinery_view.rs`). Nothing is composed here — "no machinery was
/// recorded for this conversation" and "I can't read it" are different statements, and a
/// surface that picked between them locally would eventually pick wrong.
function renderTechyState(payload) {
  if (!payload || !payload.sentence) {
    techyStateEl.hidden = true;
    techyStateEl.textContent = "";
    techyStateEl.removeAttribute("data-state");
    return;
  }
  techyStateEl.textContent = payload.sentence;
  techyStateEl.dataset.state = payload.state;
  if (payload.reason) {
    // The operator-facing reason, kept out of the sentence and visible anyway: the CEO is
    // told plainly that it is not his to fix, and whoever set RichOS up gets the path.
    const why = document.createElement("span");
    why.className = "techy-reason";
    why.textContent = payload.reason;
    techyStateEl.appendChild(why);
  }
  techyStateEl.hidden = false;
}

const betweenTurnsEl = el("between-turns");
const betweenTurnsRowsEl = el("between-turns-rows");
const betweenTurnsQuietEl = el("between-turns-quiet");

/// §1.5's between-turn lane: what the session said with no turn in flight.
///
/// Reads `payload.timeline.betweenTurns` — the gated `TimelineView`'s own field, so what is
/// drawn here is what `Timeline::view` decided may be seen, not a second opinion formed in
/// the renderer. `payload` is `null` whenever techy mode is off, and then this section is
/// hidden and EMPTIED: §3.3's rule is that the conversation surface is byte-identical with
/// the mode off, and a section that merely had `hidden` set would still be in the document.
///
/// THREE STATES, and the third is the one worth building:
///
///   1. rows -> draw them, in the order the projection gave them (journal append order,
///      never re-sorted here — the lane's `sequence` is per-lease and restarts on a
///      rotation, which is why `machinery::project_between_turns` does not sort by it);
///   2. no rows, and Rust supplied a sentence -> say the sentence. An empty box under a
///      heading reads as "broken"; the sentence says the lane is quiet AND that an older
///      conversation's silence means the record was never written;
///   3. no rows and NO sentence -> the store was unreadable, and the state line above
///      already said so. A second sentence here would be a claim the store never supported.
function renderBetweenTurns(payload) {
  betweenTurnsRowsEl.textContent = "";
  betweenTurnsQuietEl.textContent = "";
  betweenTurnsQuietEl.hidden = true;
  const rows = payload && payload.timeline && Array.isArray(payload.timeline.betweenTurns)
    ? payload.timeline.betweenTurns
    : [];
  const sentence = payload ? payload.betweenTurnsSentence : null;
  if (!payload || (!rows.length && !sentence)) {
    betweenTurnsEl.hidden = true;
    return;
  }
  for (const row of rows) {
    // Deliberately the SAME `.tl-tech` shape a technical activity row uses: this is the
    // same kind of information, and giving it a second visual language would suggest it is
    // a different kind of fact. What it does NOT get is a status word — a session update
    // has no lifecycle, and `ACTIVITY_STATE_LABEL`'s "outcome not recorded" would invent
    // one for something that never had an outcome to record.
    const wrap = document.createElement("div");
    wrap.className = "tl-tech bt-row";
    wrap.dataset.vendor = row.vendorKind || "";
    const head = document.createElement("div");
    head.className = "tl-tech-head";
    const mark = document.createElement("span");
    mark.className = "tl-activity-mark";
    mark.setAttribute("aria-hidden", "true");
    mark.textContent = "\u00b7";
    head.appendChild(mark);
    const title = document.createElement("span");
    title.className = "tl-tech-title";
    title.textContent = row.vendorKind || "";
    head.appendChild(title);
    wrap.appendChild(head);
    const detail = row.detail || {};
    if (detail.summary) {
      const sum = document.createElement("div");
      sum.className = "tl-tech-summary";
      sum.textContent = detail.summary;
      wrap.appendChild(sum);
    }
    if (Array.isArray(detail.locations) && detail.locations.length) {
      const paths = document.createElement("div");
      paths.className = "tl-tech-paths";
      for (const p of detail.locations) {
        const one = document.createElement("span");
        one.className = "tl-tech-path";
        one.textContent = p;
        paths.appendChild(one);
      }
      wrap.appendChild(paths);
    }
    betweenTurnsRowsEl.appendChild(wrap);
  }
  if (!rows.length && sentence) {
    betweenTurnsQuietEl.textContent = sentence;
    betweenTurnsQuietEl.hidden = false;
  }
  betweenTurnsEl.hidden = false;
}

/// §2.4's raw pane, filled after the node is mounted. Three answers, and every one of them
/// is a sentence rather than a blank: the bytes, "not kept this long", or "I can't read
/// it". `pane` is the element `timeline.js` created and is already in the document.
async function fillMachineryRaw(machineryId, pane) {
  if (!activeThreadId) return;
  let res;
  try {
    res = await Bridge.invoke("get_machinery_raw", { threadId: activeThreadId, machineryId });
  } catch (e) {
    pane.dataset.note = "unwired";
    pane.textContent = String(e).startsWith("mock: no such command")
      ? "The stored output isn't reachable in this build."
      : String(e);
    return;
  }
  if (res.state === "retained") {
    delete pane.dataset.note;
    pane.textContent = typeof res.payload === "string" ? res.payload : JSON.stringify(res.payload, null, 2);
    if (res.note) {
      // A truncated payload is a PREFIX. It is shown, and it is labelled, because a prefix
      // that looks whole is worse than one that says it is not.
      const note = document.createElement("div");
      note.className = "tl-tech-note";
      note.textContent = res.note;
      pane.appendChild(note);
    }
    return;
  }
  pane.dataset.note = res.state;
  pane.textContent = res.note || "";
}

// ---------------------------------------------------------------------------------------
// THE RAW-RETENTION WINDOW (§7.2 — open-items 1.4), the surface half.
//
// §7.2 IS THE CEO'S QUESTION AND NOTHING HERE ANSWERS IT. This is the control that makes
// each of his answers cost the same: three named choices, backed by `raw_retention` /
// `set_raw_retention` (main.rs -> config.rs), durable, applied the moment he picks one.
//
// UNLIKE THE DIAL ABOVE, THIS ONE HAS NO `localStorage` MIRROR. The dial caches locally
// because something has to paint before the async round trip resolves. This control governs a DELETE, and a local cache of a delete setting is a second
// answer that can disagree with the store — so there is exactly one source of truth, and
// until it answers the surface shows nothing selected rather than a guess. On an unwired
// bridge (the mock harness with these commands absent) the group stays empty and says so,
// which is the honest state for a control whose backend is not there.
// ---------------------------------------------------------------------------------------

const retentionHintEl = el("retention-hint");
const RETENTION_UNWIRED = "This build can't reach the retention setting.";

/// Bytes, in the roundest unit that is still true. Deliberately decimal (MB = 1,000,000):
/// the CEO reads this against what Finder tells him about his disk, and Finder is decimal.
function formatBytes(n) {
  if (typeof n !== "number" || !isFinite(n) || n < 0) return null;
  if (n < 1000) return n + " bytes";
  const units = ["KB", "MB", "GB", "TB"];
  let v = n / 1000;
  let i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return (v < 10 ? v.toFixed(1) : Math.round(v)) + " " + units[i];
}

/// The window in the CEO's words, from the two axes the backend reports — never from the
/// choice name, so a hand-edited `config.json` describes itself instead of borrowing the
/// nearest button's sentence.
function retentionWindowSentence(view) {
  const days = view.ageDays;
  const bytes = view.totalBytes;
  const age = days === "forever" ? null : days === 1 ? "1 day" : days + " days";
  const cap = bytes === "forever" ? null : formatBytes(bytes);
  if (!age && !cap) return "Nothing is ever removed.";
  if (age && cap) return "Kept for " + age + " or " + cap + " of output, whichever comes first.";
  if (age) return "Kept for " + age + ". No size limit.";
  return "Kept until it reaches " + cap + ", oldest first.";
}

/// What the popover says under the three choices: the window, what it costs today, and — on
/// the one call that just deleted something — what it removed.
///
/// THE EVICTION SENTENCE IS THE POINT. `evict_raw` is an `unlink` and nothing else in this
/// product would ever mention it. A CEO who tightens the window and is told "removed the
/// stored output from 3 earlier days" has been told; one who is told nothing finds out by
/// opening a row that is empty, weeks later, and cannot connect it to anything he did.
function renderRetention(view) {
  const inputs = document.querySelectorAll('input[name="raw-retention"]');
  if (!view) {
    for (const input of inputs) input.checked = false;
    if (retentionHintEl) retentionHintEl.textContent = RETENTION_UNWIRED;
    return;
  }
  for (const input of inputs) input.checked = input.value === view.choice;
  if (!retentionHintEl) return;
  const parts = [retentionWindowSentence(view)];
  const used = formatBytes(view.retainedBytes);
  if (used) parts.push("Using " + used + " now.");
  if (view.evicted > 0) {
    parts.push(
      "Removed the stored output from " +
        (view.evicted === 1 ? "1 earlier day" : view.evicted + " earlier days") +
        ". The records are still there; their output is not."
    );
  }
  if (view.choice === "custom") {
    parts.push("Set by hand in config.json, so none of the three is selected.");
  }
  retentionHintEl.textContent = parts.join(" ");
}

async function syncRetentionFromBackend() {
  renderRetention(await invokeQuiet("raw_retention"));
}

/// Pick a window. Applied at once — the backend evicts against the new setting on this call
/// rather than at the next launch — and the answer it returns is what gets rendered, so the
/// surface never claims a window the store did not take.
async function setRetentionChoice(choice) {
  const view = await invokeQuiet("set_raw_retention", { choice });
  // A refusal (an unknown choice, a write failure, an unwired bridge) must not leave the
  // radio showing a setting nothing accepted. Re-read instead of assuming.
  if (!view) return syncRetentionFromBackend();
  renderRetention(view);
}

/// THE PER-THREAD WRITE HAS NO UI CALLER ANY MORE, and that is the shape of the correction
/// of 2026-09-18, not an omission. `toggleTechyThread` lived here and was the shortcut's
/// whole implementation: one `set_techy_mode(threadId, enabled)` and a repaint. Every
/// entrance now goes through the sheet, so the per-thread tier is written by
/// `confirmTechyScope` through `set_techy_scope(scope: "thread")` — which reaches
/// `ConfigStore::apply_techy_scope`'s `TechyScope::Thread` arm, and that arm is the same
/// `techy_threads.insert(thread_id, enabled)` the old path performed. The command itself
/// stays wired and stays tested: `set_techy_mode(enabled: null)` is how a pinned
/// conversation is handed back to the tier above it (techy.js check 10), and nothing else
/// in the app can express that.

/// The global switch (§3.1: "all" must be one switch, not N toggles). Reached now only
/// when there is NO conversation on screen — see `requestTechyToggle` — because with one
/// open the CEO gets his three-way choice instead, and "all companies" is that choice's
/// first option applied through `set_techy_scope`.
async function setTechyDefault(on) {
  threadViews.clear();
  threadViewEpoch++;
  await invokeQuiet("set_techy_default", { enabled: on });
  refreshNavigation();
  // As at startup, the empty string reads the global setting. There is
  // no timeline to reload and a chat opened in the meantime owns its read.
  if (!activeThreadId) await refreshTechy("");
}

// ---------------------------------------------------------------------------------------
// §7.1'S THREE-WAY SCOPE CHOICE (the CEO's answer, 2026-09-18)
//
// His sentence, which is the acceptance criterion and not the preamble:
//
//   "By default (on first app start) the techy mode is off. But when the user toggles the
//    techy mode on while being inside a conversation thread, then there should be something
//    like a radio button choice between 3 choices. ... And the first choice should be
//    preselected after the user switches the techy mode on. That also means that later the
//    user should be able to switch off the techy mode for a given company or a given
//    thread."
//
// WHICH CONTROLS ASK: ALL OF THEM.
//
//   the settings menu's Techy Mode row  -> asks
//   the rail's "Show the technical view" switch -> asks
//   the chip in the conversation header -> asks (this is the switch-OFF path his last
//                                          sentence is about)
//   ⌘⇧T                                -> asks
//
// THE SHORTCUT WAS THE EXCEPTION FOR ONE DAY, AND THE EXCEPTION WAS WRONG. It was argued
// for here: ⌘⇧T is documented, in the hint under that very switch, as the control that
// "shows it for one conversation only", so pressing it already chose option 3, and routing
// it through a sheet whose first option is preselected would make ⌘⇧T + Enter turn the
// technical view on everywhere. Read again, that argument rests entirely on a sentence THIS
// FILE WRITES — the hint is ours, not his — and his own sentence has no exception in it:
// "when the user toggles the techy mode on while being inside a conversation thread, then
// there should be something like a radio button choice between 3 choices". A shortcut is a
// way of toggling it on. So the hint now promises the choice, the shortcut opens the sheet
// with his first option preselected, Enter confirms it, and the inversion the old argument
// feared is gone with the promise it was reading: nothing in the product tells him ⌘⇧T
// means one conversation any more.
//
// AND ON THE OPENING SCREEN THERE IS NO CHOICE TO MAKE. With no conversation open, "this
// company" and "this conversation" have no referent, so two of the three options are dead;
// the switch writes the global default directly. A radio group with one live option is a
// question pretending to be a choice.
//
// THE PRESELECTION IS THE SAME IN BOTH DIRECTIONS. He specified it for switch-on. Nothing
// in the store argues for a different one on switch-off, and one preselection a person can
// learn once beats two that have to be checked every time. What stops an accidental
// app-wide flip is the explicit confirm button, not a defensive preselection.
// ---------------------------------------------------------------------------------------

/// What the sheet is currently asking about: `{ on }`, or `null` when it is closed.
let techyScopeAsk = null;

/// This conversation's company, or `null`. Read from `activeContext` — the AUTHORITATIVE
/// binding — and never from the renderer's own idea of what is selected, which is the same
/// rule the scope crumb follows. `null` hides the middle option, because
/// `ConfigStore::apply_techy_scope` refuses a company scope without one and offering a
/// choice the store will reject is worse than offering two.
function techyCompanyOfActive() {
  return activeContext && activeContext.entity_id ? activeContext.entity_id : null;
}

function techyScopeInputs() {
  return techyScopeEl ? Array.from(techyScopeEl.querySelectorAll('input[name="techy-scope"]')) : [];
}

/// Open the choice. `on` is the direction the CEO just asked for, which is what the title
/// and the confirm button say out loud — he is never left to infer which way a confirm
/// goes from which switch he touched.
function openTechyScope(on) {
  if (!techyScopeEl) return;
  techyScopeAsk = { on };
  techyScopeTitleEl.textContent = on ? "Turn on the technical view" : "Turn off the technical view";
  techyScopeConfirmEl.textContent = on ? "Turn it on" : "Turn it off";
  const company = techyCompanyOfActive();
  if (techyScopeCompanyEl) techyScopeCompanyEl.hidden = !company;
  // HIS FIRST CHOICE, EVERY TIME THE SHEET OPENS. Deliberately reset rather than left where
  // he put it last: "preselected" is a property of the question, not a memory of the
  // previous answer, and a sheet that reopened on "this conversation only" would quietly
  // stop matching the sentence it was built from.
  for (const input of techyScopeInputs()) input.checked = input.value === TECHY_SCOPE_PRESELECTED;
  techyScopeEl.hidden = false;
  // THE MENU THAT ASKED IT CLOSES. Settings is above this sheet, as above every overlay (second
  // review of 9463220ef, finding 2), so a menu left open would cover its Turn it on and Cancel at
  // the app's minimum window; the button stays on top, and pressing it opens the menu again.
  if (window.RichSettings && window.RichSettings.close) window.RichSettings.close(false);
  const first = techyScopeInputs()[0];
  if (first) first.focus();
}

/// Close WITHOUT applying anything.
///
/// The repaint is the load-bearing half. Both entrances are checkboxes, and a checkbox
/// flips ITSELF on the click that opens this sheet — so a cancel that only hid the sheet
/// would leave a switch showing a state the store never took, which is precisely the
/// disagreement this slice exists to remove. Repainting from the model is what makes Cancel
/// and Escape truthful.
function closeTechyScope() {
  if (!techyScopeEl) return;
  techyScopeAsk = null;
  techyScopeEl.hidden = true;
  renderTechyChip();
  renderTechySettings();
}

/// Apply the tier he picked, and render what the STORE took rather than what was asked.
async function confirmTechyScope() {
  if (!techyScopeAsk || !activeThreadId) return closeTechyScope();
  const on = techyScopeAsk.on;
  const picked = techyScopeInputs().find((i) => i.checked);
  const scope = picked ? picked.value : TECHY_SCOPE_PRESELECTED;
  threadViews.clear();
  threadViewEpoch++;
  const threadId = activeThreadId;
  const mode = await invokeQuiet("set_techy_scope", { threadId, scope, enabled: on });
  if (threadId !== activeThreadId) return closeTechyScope();
  techyScopeAsk = null;
  techyScopeEl.hidden = true;
  // A refusal (an unknown scope, a write failure, an unwired bridge) must not leave the
  // surface claiming a state nothing accepted. `invokeQuiet` returns null on rejection, and
  // the repaint below puts every switch back to what the store still says.
  if (!mode) {
    renderTechyChip();
    renderTechySettings();
    return;
  }
  techy = mode;
  refreshNavigation();
  renderTechyChip();
  renderTechySettings();
  // §3.4: "Toggling re-renders the thread in place, from the journal. No reload, no
  // navigation." The scroll position is the CEO's and is preserved across the swap.
  const top = conversationEl.scrollTop;
  await loadTimeline();
  conversationEl.scrollTop = top;
}

/// THE ONE ENTRANCE every scope-ambiguous switch goes through.
///
/// `on` is the direction asked for. Inside a conversation it becomes the question; on the
/// opening screen, where two of the three options have no referent, it is applied at the
/// only tier that means anything.
function requestTechyToggle(on) {
  if (!activeThreadId) return setTechyDefault(on);
  openTechyScope(on);
}

// THE CHIP LEADS BACK TO THE ONE SWITCH (round 27, NOTES.md "The header chip"): it opens the
// Settings panel with the Technical view switch focused, where turning it off asks where, as
// turning it on did. It is a state indicator with a way back to its control, not a second one.
if (techyChipEl) {
  techyChipEl.addEventListener("click", () => window.RichSettings.openMenu({ focus: "#set-techy" }));
}
if (techyScopeCancelEl) techyScopeCancelEl.addEventListener("click", closeTechyScope);
if (techyScopeConfirmEl) techyScopeConfirmEl.addEventListener("click", confirmTechyScope);

/// ENTER CONFIRMS THE PRESELECTED ANSWER, which is what keeps ⌘⇧T a shortcut.
///
/// The sheet opens with focus on his first option and Escape already cancels it
/// (`POPUP_CLOSERS`), so with this line the whole act is two keystrokes — ⌘⇧T, Enter —
/// and the question costs him one of them. Without it Enter does nothing at all here: the
/// panel is a `div`, not a `form`, so there is no implicit submission for a radio to
/// trigger, which is worth writing down because "Enter probably works, it is a dialog" is
/// exactly the assumption this listener exists to replace. Measured, not assumed.
///
/// A FOCUSED BUTTON ANSWERS ENTER ITSELF and is left alone: WebKit fires `click` on it from
/// the same keystroke, so confirming here as well would run `confirmTechyScope` twice, and
/// Enter on Cancel — where his hand is deliberately not on the confirm — would confirm.
/// Modified Enter is left to the platform.
if (techyScopeEl) {
  techyScopeEl.addEventListener("keydown", (e) => {
    if (e.key !== "Enter" || e.shiftKey || e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.target && e.target.tagName === "BUTTON") return;
    e.preventDefault();
    confirmTechyScope();
  });
}

// The Settings panel's Technical view row, the ONE switch for the view since round 27.
// Registering the capability is also what makes the row appear at all — settings-button.js
// omits it until a host provides one, so the component still works on a page with no shell
// behind it and carries no dead toggle there.
window.RichSettings.registerTechy({
  // The resolved read and the scope-asking write, the same pair ⌘⇧T uses.
  read: () => techyOn(),
  write: (on) => requestTechyToggle(on),
});
for (const input of document.querySelectorAll('input[name="raw-retention"]')) {
  input.addEventListener("change", () => setRetentionChoice(input.value));
}

// ---------------------------------------------------------------------------------------
// Keyboard (§18)
// ---------------------------------------------------------------------------------------
/// Arrow-key movement inside a list of buttons. Every control in the rail is a real
/// `<button>`, so Tab already reaches all of them; this is the faster path §3.4 calls
/// "keyboard navigation is mandatory", not a substitute for tab order.
function moveListFocus(e, selector) {
  if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
  const items = Array.from(e.currentTarget.querySelectorAll(selector));
  if (!items.length) return;
  const at = items.indexOf(document.activeElement);
  const next = e.key === "ArrowDown" ? (at + 1) % items.length : (at - 1 + items.length) % items.length;
  items[next].focus();
  e.preventDefault();
}

railNavEl.addEventListener("keydown", (e) =>
  moveListFocus(e, ".nav-group-label.is-selectable, .nav-thread")
);

document.addEventListener("keydown", (e) => {
  const mod = e.metaKey || e.ctrlKey;
  if (matchesProjectShortcut(e)) {
    e.preventDefault();
    openSearch();
    return;
  }
  // §18 asks for a CONFIGURABLE new-thread shortcut. It is fixed here — there is no
  // shortcut-preferences surface in the app, and inventing one is not this slice's work.
  if (mod && !e.shiftKey && (e.key === "n" || e.key === "N")) {
    e.preventDefault();
    newChatShortcut();
    return;
  }
  // §3.3: "v1 access = a keyboard shortcut, plus one line in Settings." This is the
  // shortcut. Shift is what keeps it clear of the new-thread binding above, which is
  // deliberately `mod` WITHOUT shift.
  //
  // AND IT ASKS WHERE IT APPLIES, LIKE EVERY OTHER ENTRANCE (§7.1, corrected 2026-09-18).
  // It used to be the one techy control that applied a scope without asking — it pinned
  // this conversation, on the reading that the hint under the rail's switch had already
  // named a scope on its behalf. THE CEO'S SENTENCE HAS NO EXCEPTION IN IT: "when the user
  // toggles the techy mode on while being inside a conversation thread, then there should
  // be something like a radio button choice between 3 choices", and pressing a shortcut is
  // a way of toggling it on. An entrance that answers the question for him is one he cannot
  // see, so this one asks too, with his first choice preselected; Enter confirms, which
  // makes the whole cost of the correction one extra keypress. The hint under the switch
  // promises the CHOICE now rather than one conversation, because that promise was the
  // whole foundation the old reading stood on — see `renderTechySettings`.
  //
  // ON THE OPENING SCREEN IT IS UNCHANGED, which is to say it does nothing. Two of the
  // three options have no referent with no conversation open, and this key has never
  // written the global default: `requestTechyToggle`'s no-thread branch belongs to the
  // switches that are actually drawn on that screen, and this key is not one of them.
  if (mod && e.shiftKey && (e.key === "t" || e.key === "T")) {
    e.preventDefault();
    if (activeThreadId) openTechyScope(!techyOn());
    return;
  }
  // THE SIDEBAR, ⌘⇧S (output side-panel PRD §8): the shortcut the CEO showed in Codex, the
  // same as clicking the toggle at the top left of the conversation. No text field here binds
  // ⌘⇧S, so it is taken wherever focus is, like ⌘K. `code` as well as `key`, because
  // ⌘⇧ on some layouts reports a shifted character for the letter.
  if (mod && e.shiftKey && !e.altKey && (e.key === "s" || e.key === "S" || e.code === "KeyS")) {
    e.preventDefault();
    toggleSidebar();
    return;
  }
  // THE OUTPUT PANEL, ⌘⇧O (output side-panel PRD §6.8): the same as either Output button.
  // Only while a conversation is on screen — there is no thread's output to open anywhere
  // else, and `RichOutput.toggle` does nothing without one. No text field binds ⌘⇧O.
  if (mod && e.shiftKey && !e.altKey && (e.key === "o" || e.key === "O" || e.code === "KeyO")) {
    if (!window.RichOutput || !activeThreadId || (mainView !== "conversation" && mainView !== "opening")) return;
    e.preventDefault();
    const from = document.activeElement && document.activeElement !== document.body ? document.activeElement : null;
    window.RichOutput.toggle({ returnTo: from });
    return;
  }
  if (e.key === "Escape") {
    // §18 asked for "Escape closes overlays and inspector detail" and this used to BE that
    // sentence: eight `if (!someEl.hidden) return closeSomething()` lines. The CEO's rule is
    // wider and it is the one that governs now — see `dismissTopmostPopup` below.
    if (dismissTopmostPopup()) return;
    if (isNarrow() && railOpen) return setRailOpen(false);
  }
});

// ---------------------------------------------------------------------------------------
// ESCAPE CLOSES EVERY POPUP, INCLUDING THE NEXT ONE SOMEBODY WRITES
// ---------------------------------------------------------------------------------------
//
// CEO, 2026-09-17, item 1 of his v1.0.2 list, verbatim:
//
//     "The user must always be able to close any popup of any kind by simply tapping the
//      escape key on the keyboard i.e. without having to click anything"
//
// WHAT WAS HERE BEFORE WAS A LIST, AND A LIST IS WHAT FAILED HIM. The handler above named
// eight surfaces. The window ships more than eight: `#assertiveness-popover` — the gear, the
// most-used popup in the product — was never in it, and neither were `#setup-sheet`,
// `#memory-setup`, `#set-menu`, `#repositories-sheet` or `#home-prefs`.
// Three of those carry their OWN Escape handler bound to the popup element, which means each
// works only while focus is inside it: click the dimmed area beside a permission request and
// the keyboard could no longer answer it at all. Adding seven more lines to the list would
// have fixed today and left tomorrow's popup out, so the enumeration is DERIVED instead:
//
//   * POPUP_SELECTOR asks the DOM what is a popup, by the structure the stylesheet already
//     gives one (`.overlay`, `.popover`, `.menu`, `.setmenu`, `role="dialog"`, `role="menu"`)
//     plus anything that declares itself with `data-dismiss`. A popup added next month is in
//     the enumeration the moment it is written, with nothing to remember;
//   * `data-dismiss` says HOW a surface closes, on the surface, where the person adding one
//     is already typing. `escape` means Escape closes it outright; `control:#a,#b` means
//     Escape does exactly what the first of those controls that is on screen and enabled
//     does, and NOTHING when none of them is — which is how a sheet that must not be
//     dismissed mid-install stays put without Escape needing to know why;
//   * `escape.js` in the acceptance suite refuses any structurally-a-popup element that
//     carries no declaration, so the marker cannot be forgotten quietly. Its positive control
//     plants an undeclared popup and watches that check go red.
//
// TOPMOST FIRST, AND "TOPMOST" IS MEASURED RATHER THAN RANKED. The old list was an order
// somebody chose; this reads the stacking the browser actually paints — computed `z-index`
// descending, ties broken by document order descending, which is CSS's own painting rule.
// So `#home-prefs` (340) outranks `#set-menu` (301) outranks `.menu` (70) outranks `.overlay`
// (60) outranks `#slideover` (31) outranks `#inspector` and `.popover` (20) because that is
// what the stylesheet says, and a restyle moves the dismissal order with the paint order
// instead of leaving the two disagreeing.

/// Everything the window can put ON TOP of the conversation. Structure first — a popup is
/// recognized by what it IS, not by having been remembered — and `[data-dismiss]` for the
/// panels that are dismissible without looking like a dialog (`#inspector`, `#slideover`).
const POPUP_SELECTOR =
  '[data-dismiss], .overlay, .popover, .menu, .setmenu, [role="dialog"], [role="menu"]';

/// Surfaces owned by a file this handler cannot edit, declared from outside it.
///
/// `#home-prefs` is built by `home.js` and is the home screen's own dialog. It carries an
/// Escape listener on its wrapper, so it closes while focus is inside it — and `openSettings`
/// focuses the first company row, which does not exist yet on the paint that opens the sheet
/// (the rows arrive from an async `home_entity_row`) and never exists at all on a copy with no
/// companies. On that machine Escape did nothing whatsoever. The declaration belongs in
/// `home.js` beside the element; it is here because that file is owned by another change in
/// flight today, and moving it is a two-line follow-up that changes nothing on screen.
const EXTERNAL_DISMISS = [["#home-prefs", "control:#home-prefs-done"]];

/// Painted, and not merely un-`hidden`: a surface inside a hidden ancestor is not on screen,
/// and Escape closing something invisible is indistinguishable from Escape doing nothing.
function isOnScreen(node) {
  for (let n = node; n && n.nodeType === 1; n = n.parentElement) {
    if (n.hidden) return false;
    const style = window.getComputedStyle(n);
    if (style.display === "none" || style.visibility === "hidden") return false;
  }
  return true;
}

/// **PAINTED WHERE IT CLAIMS TO BE — the question `isOnScreen()` above cannot answer.**
///
/// `isOnScreen()` walks ancestors for `hidden`, `display` and `visibility`, and has no idea
/// what is painted over what. A full-screen surface therefore leaves every popup under it
/// enumerated as open and answerable by a key the CEO is pressing AT THE SURFACE. It has cost
/// him the same thing three times: the opening curtain over the engine offer (`5bd7d4e5`,
/// `setup.js` case 19), the home screen over the same offer (`617b4c9e`, `escape.js` B7), and
/// both were closed where they happened rather than here.
///
/// **ASKED OF THE COMPOSITOR, NOT OF THE STACKING RULES.** What is painted at the middle of
/// this popup's own box? `home.js`'s `popupPaintedOverThisScreen` settled on this derivation
/// after the obvious one — "computed z-index greater than mine" — read `#set-menu` (no
/// z-index of its own, painted at 300 by the `.settings` wrapper) as behind the picture and
/// ate the Escape that closes the most-used menu in the product. `elementFromPoint` needs no
/// rule about stacking contexts, transforms or inherited z-indexes: those are precisely what
/// it is asking the browser to have already resolved. ONE sample, at the center, because that
/// is the point a surface is least likely to be partly covered at.
///
/// **ITS BLIND SPOT, NAMED HERE RATHER THAN DISCOVERED LATER.** This is a HIT test, not a
/// paint. A cover with `pointer-events: none` is invisible to it — and the opening curtain is
/// exactly that (`.splash`, `splash.css:22`, opaque and click-through for its whole life). So
/// this is a FLOOR under the two surface guards and not a replacement for either; `escape.js`
/// B8 asserts the blind spot so that a later reader cannot delete `splash.js`'s guard on the
/// belief that this line covers it.
///
/// **EVERY FAILURE ANSWERS `true`**, which is the behavior this file had before the test
/// existed. A popup wedged shut by a guard that got its own arithmetic wrong is worse than the
/// defect it closes.
function isPainted(node) {
  try {
    const box = node.getBoundingClientRect();
    // No box is not evidence of being covered — it is a different question, and `isOnScreen`
    // is the one that answers it.
    if (box.width <= 0 || box.height <= 0) return true;
    const x = box.left + box.width / 2;
    const y = box.top + box.height / 2;
    // `elementFromPoint` answers null outside the viewport, which would read as covered. A
    // popup scrolled or positioned off the edge is not this check's business.
    if (x < 0 || y < 0 || x >= window.innerWidth || y >= window.innerHeight) return true;
    const hit = document.elementFromPoint(x, y);
    if (!hit) return true;
    // Its own panel, its own scrim, its own buttons: a hit INSIDE the surface is the surface.
    return hit === node || node.contains(hit);
  } catch (e) {
    return true;
  }
}

/// The surface a match belongs to. A `role="dialog"` panel nested inside its own scrim wrapper
/// (`#home-prefs`) must close the WRAPPER — hiding the panel alone would leave the dimmed
/// sheet over the whole window with nothing on it.
function popupRoot(node) {
  return node.closest("[data-dismiss]") || node;
}

/// Every popup currently on screen, topmost first.
function openPopups() {
  for (const [selector, spec] of EXTERNAL_DISMISS) {
    const node = document.querySelector(selector);
    if (node && !node.hasAttribute("data-dismiss")) node.setAttribute("data-dismiss", spec);
  }
  const roots = [];
  for (const node of document.querySelectorAll(POPUP_SELECTOR)) {
    const root = popupRoot(node);
    if (roots.indexOf(root) === -1 && isOnScreen(root)) roots.push(root);
  }
  return roots.sort((a, b) => {
    const za = Number.parseInt(window.getComputedStyle(a).zIndex, 10) || 0;
    const zb = Number.parseInt(window.getComputedStyle(b).zIndex, 10) || 0;
    if (za !== zb) return zb - za;
    // Equal z-index: the one later in the document paints on top, so it is dismissed first.
    return a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? 1 : -1;
  });
}

/// What each surface's own close actually IS. `control:` surfaces are absent on purpose —
/// their answer is the button they name, so there is nothing to keep in step here.
const POPUP_CLOSERS = {
  "thread-menu": closeThreadMenu,
  "search-overlay": closeSearch,
  "entity-picker": closeEntityPicker,
  "new-chat-menu": () => closeNewChatMenu(true),
  "corrections-overlay": closeCorrections,
  "feedback-overlay": closeFeedback,
  slideover: closeSlideOver,
  inspector: closeWorkerInspector,
  // Escape CANCELS the scope choice — it does not apply the preselected option. Escape is
  // the way out of a question, never a silent answer to it, and this closer repaints the
  // switch that opened the sheet so backing out leaves nothing claiming a state the store
  // never took.
  "techy-scope": closeTechyScope,
  "set-menu": () => window.RichSettings && window.RichSettings.close(true),
  // The menu of the navigation rail's three dots (round 177): focus goes back to the dots if it was in it.
  "nr-menu": () => window.RichNavMore.close(el("nr-menu").contains(document.activeElement)),
  // The resources square's view menu (round 47): closes and hands focus back to the square.
  "res-menu": () => window.RichResources && window.RichResources.closeMenu(),
  // One level at a time (output side-panel PRD §6.8): a file back to the list, the list to
  // closed. `RichOutput.escape` reads the panel's own state, so the step is the panel's.
  outpanel: () => window.RichOutput && window.RichOutput.escape(),
  "rich-profile": () => window.RichProfile.close(),
};

/// Close the topmost popup. Returns whether one was on screen — NOT whether it went away:
/// a `control:` surface with no control on screen has answered Escape by refusing it, and
/// Escape must not then fall through and close something underneath it instead.
function dismissTopmostPopup() {
  const open = openPopups();
  if (!open.length) return false;
  return dismissPopup(open[0]);
}

/// Close ONE named surface by its own declared way out: what Escape does to the topmost, done
/// to a surface the caller names. The navigation rail uses it (round 58): a press on a rail
/// place closes the sheet or palette in the content area by that surface's own close, whatever
/// sits above it (the Bust a bug panel stays).
function dismissPopup(top) {
  // A KEY PRESSED AT A PICTURE DOES NOT ANSWER WHAT IS BEHIND THE PICTURE, and this is where
  // that holds for every covering surface rather than for the two that thought to say so. It
  // returns TRUE — Escape has been ANSWERED, by being refused — for the same reason a
  // `control:` surface with no control on screen does: the alternative is falling through to
  // something else underneath, which is the defect one layer down.
  //
  // `openPopups()` is deliberately left alone. It answers "is something asking him a
  // question", which stays true while a sheet is momentarily covered — `init()`'s focus
  // condition at the foot of this file depends on that being true at boot, when the offer is
  // open behind a curtain that has not lifted yet (`327cbc7a`). Only DISMISSAL cares what he
  // is looking at.
  if (!isPainted(top)) return true;
  const spec = top.getAttribute("data-dismiss") || "";
  if (spec.indexOf("control:") === 0) {
    for (const selector of spec.slice("control:".length).split(",")) {
      const control = document.querySelector(selector.trim());
      if (control && isOnScreen(control) && !control.disabled) {
        control.click();
        break;
      }
    }
    return true;
  }
  const closer = POPUP_CLOSERS[top.id];
  if (closer) {
    closer();
    return true;
  }
  // THE HONEST FALLBACK, and it is deliberately blunt. A popup that is structurally a popup
  // and names no way of closing itself still has to close, because the CEO's rule has no
  // "unless somebody forgot" in it. Hiding it runs none of the surface's own cleanup, which
  // is exactly why `escape.js` fails the build over a missing declaration rather than
  // letting this line quietly stand in for one.
  top.hidden = true;
  return true;
}

/// The enumeration, exposed so the acceptance suite derives its list of surfaces from the
/// SAME query the product uses instead of a copy of it. A copy would drift, and a test that
/// re-implements the rule proves the test rather than the product (`tests/lib/harness.js`,
/// rule 1). `open()` closes nothing and moves nothing on screen; the one thing it writes is
/// `EXTERNAL_DISMISS`'s declaration onto its element, which is idempotent and is the same
/// stamp a real Escape would apply a moment later.
window.RichDismiss = {
  selector: POPUP_SELECTOR,
  open: openPopups,
  dismissTopmost: dismissTopmostPopup,
  dismiss: (node) => dismissPopup(node),
  question: openQuestion,
};

// ---------------------------------------------------------------------------------------
// A QUESTION OWNS THE WINDOW UNTIL IT IS ANSWERED — Ray's candidate .16 audit, row B1b
// ---------------------------------------------------------------------------------------
//
// HIS MEASUREMENT: *"With the sheet up, the whole app subtree is still in the AX tree, the
// composer holds focus and accepts typed characters, and the top-right Settings control is
// still clickable and takes focus away from the sheet."* Reproduced under WebKit at 1400x950
// on `setup: "missing-engine"`, curtain gone: `#input`, `#rail-settings` and `#set-btn` each
// took focus on `.focus()`, and a click on `#set-btn` opened `#set-menu` OVER the sheet
// (`hidden=false`, `aria-expanded=true`) — so the half of his sentence that says the control
// "does nothing" is kinder than what the window actually does.
//
// `aria-modal="true"` IS A PROMISE AND `inert` IS THE ONLY THING THAT KEEPS IT. The sheet has
// carried that attribute since it was written; nothing in the window ever made it true.
//
// WHY THE TWO OBVIOUS FIXES ARE NOT THE FIX, and both were measured rather than argued:
//
//   * MOVING THE SHEET TO BODY LEVEL closes nothing. `.settings` is mounted against
//     `document.body` (`settings-button.js:748`) at z-index 300 — §15's "on every screen" —
//     and an `.overlay` is 60 wherever it lives. Measured stack at the button's own center
//     with the offer up: `set-btn@auto` inside `settings@300`, above `setup-sheet@60`.
//   * MARKING `#app` INERT cannot be done from inside `#app`: `#setup-sheet` is a child of it
//     (`index.html:936` against `:100`), so the one attribute would inert the question too.
//
// SO WHAT IS MARKED IS THE COMPLEMENT OF THE QUESTION'S OWN ANCESTOR CHAIN: at every level
// from the sheet up to `<html>`, every sibling that is not on the chain. That needs no opinion
// about where a sheet lives — a sheet moved to `<body>` tomorrow is covered by the same walk —
// and it reaches `.settings` precisely because `<body>` is on the chain.
//
// WHICH SHEETS, AND WHY NOT EVERY OVERLAY. The trigger is the declaration
// already on the element: `aria-modal="true"` AND a `data-dismiss` that names a CONTROL rather
// than `escape`. That pair is "a question with one named way out" — `#setup-sheet` and
// `#memory-setup`, the two first-run questions, and the two whose backdrop deliberately does
// not dismiss them (`704b4596`). The other five (`#search-overlay`, `#entity-picker`,
// `#corrections-overlay`, `#feedback-overlay`, `#techy-scope`) are dismissed from OUTSIDE
// themselves, so "the outside is unavailable" is not what they mean and enforcing it there is
// a different change from this one. None of them makes the promise any more (nightly 48's walk,
// D24): with `aria-modal` on Corrections and focus inside it, WebKit left the Settings button out
// of the accessibility tree, so Bust a bug could not be reached from there, though Settings sits
// above them on purpose. `#techy-scope` followed (second review of 9463220ef, finding 2): it was
// aria-modal at z-index 310 over Settings; it is an ordinary overlay below it now, and the menu
// that opens it closes as it does (`openTechyScope`).
//
// EVERY MARK IS SIGNED (`data-question-inert`) AND ONLY SIGNED MARKS ARE CLEARED, so a subtree
// that is inert for its OWN reason — `home.js` holds `#app` inert while the opening screen is
// up — is never un-inerted by this file on its way past.
//
// ONLY THE TWO FIRST-RUN QUESTIONS (review rv-20261010T081721Z-66ba5386-a4d1 finding 2, the
// whole class). This selector also matched six sheets the Settings menu itself opens (Claude
// accounts, the quota, the phone, repositories, dictation) and the quit question, and each one
// inerted Settings with the rest of the window: after D24 had made Settings reachable over
// Corrections, it was still dead over these. None of them claims `aria-modal` any more, so the
// two first-run questions, `#setup-sheet` and `#memory-setup`, are what this matches, and they
// keep holding Settings back as Ray's B1b asked (`tests/setup.js` check 20; the CEO's common-
// sense exception to §15, 2026-10-10). `ui/tests/appearance.js` check 7c finds every other
// overlay from the shipped markup and CSS and holds Settings on top and reachable over each.

/// A modal question: it asks, and the only way out is the control it names.
const QUESTION_SELECTOR = '.overlay[aria-modal="true"][data-dismiss^="control:"]';

/// The question currently on screen, or null. Topmost is irrelevant here — `init()` asks these
/// one at a time and holds the next one back, so two are never up together.
function openQuestion() {
  for (const node of document.querySelectorAll(QUESTION_SELECTOR)) {
    if (!node.hidden && isOnScreen(node)) return node;
  }
  return null;
}

/// D21 (nightly 47): Tab on the last control of a modal question walked out of the sheet onto
/// the page itself (`AXWebArea`), where nothing is ringed. A question keeps Tab inside: past
/// the last stop it returns to the first, and Shift+Tab from the first goes to the last.
document.addEventListener("keydown", (event) => {
  if (event.key !== "Tab" || event.defaultPrevented) return;
  const q = openQuestion();
  if (!q) return;
  const stops = [...q.querySelectorAll('button, a[href], input, select, textarea, [tabindex]:not([tabindex="-1"])')]
    .filter((n) => !n.disabled && n.tabIndex >= 0 && !n.closest("[inert]") && n.offsetParent !== null);
  if (!stops.length) return;
  // The sheet moves focus itself, so the next stop is the same in every webview setting (WebKit's
  // "Tab highlights each item" off would otherwise skip the buttons) and never the page.
  const at = stops.indexOf(document.activeElement);
  const step = event.shiftKey ? -1 : 1;
  const to = at === -1 ? (event.shiftKey ? stops.length - 1 : 0) : (at + step + stops.length) % stops.length;
  event.preventDefault();
  stops[to].focus();
});

function syncQuestionInert() {
  for (const marked of document.querySelectorAll("[data-question-inert]")) {
    marked.removeAttribute("inert");
    marked.removeAttribute("data-question-inert");
  }
  const question = openQuestion();
  if (!question) return null;
  // A QUESTION THAT IS NOT THE FRONT SURFACE DOES NOT OWN THE WINDOW, and this line is what
  // stops the two guards in this file fighting each other. An `inert` subtree is removed from
  // HIT TESTING in WebKit — measured: with a full-screen cover marked inert, `elementFromPoint`
  // at the covered sheet's center answers the sheet — so inerting whatever is painted in front
  // of a question would blind `isPainted()` and hand `escape.js` B8's defect straight back.
  // While something is genuinely in front, nothing is marked; the observer runs again the
  // moment that thing goes, and the window is claimed then. (The opening curtain is not one of
  // these: `.splash` is `pointer-events: none`, so it never claims to be in front.)
  if (!isPainted(question)) return null;
  for (let node = question; node && node.parentElement; node = node.parentElement) {
    for (const sibling of node.parentElement.children) {
      if (sibling === node) continue;
      // Nothing that is not painted, and nothing already held inert by its own owner.
      if (sibling.tagName === "SCRIPT" || sibling.tagName === "STYLE" || sibling.tagName === "LINK") continue;
      if (sibling.hasAttribute("inert")) continue;
      sibling.setAttribute("inert", "");
      sibling.setAttribute("data-question-inert", "");
    }
  }
  return question.id;
}

/// DERIVED FROM THE DOM, NOT FROM CALL SITES. `openSetupSheet`, `closeSetupSheet` and the
/// memory question's four entrances all move the same attribute, and a list of them is a list
/// somebody's next sheet is missing from. `childList` as well as `hidden`, because `.settings`
/// and the curtain are MOUNTED rather than un-hidden, and a control that arrives while a
/// question is up must arrive inert.
if (typeof MutationObserver === "function") {
  new MutationObserver(syncQuestionInert).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ["hidden"],
    childList: true,
    subtree: true,
  });
}
syncQuestionInert();

// ---------------------------------------------------------------------------------------
// APPEARANCE AND IDENTITY (CEO ruling §15, and his correction to round 10.1)
// ---------------------------------------------------------------------------------------

/// Reconcile the pre-paint mirror against the durable truth in config.rs.
///
/// `theme-boot.js` painted the first frame from `localStorage` because an async round trip
/// cannot decide frame one. That mirror can be stale (a preference set on another launch)
/// or absent (a webview that lost its storage). This is where the two are made to agree,
/// and the direction is fixed: THE BACKEND WINS. A mirror that could overwrite the store
/// would be a second place the decision is made, which is how a preference starts flipping
/// between launches for no reason the CEO can see.
window.RichOxford.onChange(() => scheduleRender());

async function syncAppearanceFromBackend() {
  const durable = await invokeQuiet("get_appearance");
  if (durable) window.RichTheme.sync(durable);
  // THE OXFORD COMMA (CEO, 2026-10-19): the stored choice decides how Claude's words are drawn,
  // and the Settings row reads and writes it. A switch redraws the conversation at once.
  if (durable && typeof durable.oxford_comma === "boolean") window.RichOxford.setKeeping(durable.oxford_comma);
  window.RichSettings.registerOxford({
    read: () => window.RichOxford.keeping(),
    write: (on) => {
      window.RichOxford.setKeeping(on);
      invokeQuiet("set_oxford_comma", { keep: !!on });
    },
  });
  // Register the durable half only NOW, after the sync — registering earlier would let a
  // keystroke during boot write the mirror's value back over the store's.
  window.RichSettings.registerDurable({
    saveTheme: (pref) => invokeQuiet("set_theme", { theme: pref }),
    saveScale: (pct) => invokeQuiet("set_font_scale", { scale: pct }),
  });
  window.RichSettings.paint();
}

/// HIS INITIALS IN A CIRCLE at the very bottom of the navigation rail (design round 58, CEO
/// 2026-11-06: "The user's name (reduced to a circle with initials like in the Codex app)"),
/// moved there from the sidebar's foot.
///
/// THE UNSET STATE IS THE COMMON ONE and it is rendered honestly: a plain person outline, no
/// letters, because inventing two is the thing his correction to round 10.1 forbids. On the
/// rail every item is a button, so the circle always opens Settings, on the name field while
/// there is no name (`nav-rail.js`).
async function renderUserIdentity() {
  const who = (await invokeQuiet("get_user_identity")) || { name: null, initials: null };
  const field = el("user-name-input");
  // Never clobber what he is mid-way through typing.
  if (field && document.activeElement !== field) field.value = who.name || "";
  if (window.RichNavRail) window.RichNavRail.setIdentity(who);
}

const userNameInput = el("user-name-input");
if (userNameInput) {
  // Written on `change` (blur or Enter), not on every keystroke: the store rewrites the
  // whole file on every set, and a per-keystroke write would put "A", "Al", "Ale" on disk
  // on the way to "Alex".
  userNameInput.addEventListener("change", async () => {
    await invokeQuiet("set_user_name", { name: userNameInput.value });
    await renderUserIdentity();
  });
  userNameInput.addEventListener("keydown", (e) => {
    if (e.key === "Enter") userNameInput.blur();
  });
}

// ---------------------------------------------------------------------------------------
// Init
// ---------------------------------------------------------------------------------------
async function init() {
  // The rail header is the WORDMARK now (§15), inlined in index.html — the company is a
  // `rail-group` in the sidebar below. `get_company_name` and its store are untouched and
  // still the source for anything that needs the company; this element is kept, hidden, so
  // the name is still queryable rather than deleted from the surface entirely.
  try {
    railCompanyEl.textContent = await Bridge.invoke("get_company_name");
  } catch (_e) {
    railCompanyEl.textContent = COMPANY_LABEL_FALLBACK;
  }

  // APPEARANCE (§15). `theme-boot.js` already painted the first frame from its synchronous
  // mirror; this is the reconciliation, and config.rs wins. `RichTheme.sync` corrects the
  // mirror when the two disagree — never the other way round — so a preference set on
  // another launch, or a webview that lost its storage, lands on the durable answer.
  await syncAppearanceFromBackend();
  await renderUserIdentity();
  syncAssertivenessFromBackend();
  syncModelsFromBackend();
  // The GLOBAL techy default at launch, so the Settings line is honest before any thread is
  // opened. The per-thread answer arrives with the thread (`openThread`).
  await refreshTechy("");

  if (!/Mac|iPhone|iPad/.test(navigator.platform || "")) el("nav-search-kbd").textContent = "Ctrl+K";
  el("rail-new-kbd").textContent = NEW_CHAT_KEY;

  // Durable rail preferences (nav.rs): width, collapsed entity set, pins, renames.
  navPrefs = await invokeQuiet("nav_state");
  if (!navPrefs)
    navPrefs = {
      sidebar_width: RAIL_DEFAULT,
      inspector_width: INSPECTOR_DEFAULT,
      output_width: 400,
      sidebar_collapsed: false,
      collapsed_entities: [],
      company_order: [],
      pinned_threads: [],
      archived_threads: [],
      renamed_threads: {},
    };
  if (navPrefs.company_order?.length) {
    window.dispatchEvent(new Event("richos:company-order-changed"));
  }
  applyRailWidth(navPrefs.sidebar_width || RAIL_DEFAULT);
  // §25: "Worker-pane width can be changed directly and survives relaunch."
  applyInspectorWidth(navPrefs.inspector_width || INSPECTOR_DEFAULT);
  // The Output panel's split width (output side-panel PRD §9.5); never "open completely".
  if (window.RichOutput && window.RichOutput.setSplitWidth) window.RichOutput.setSplitWidth(navPrefs.output_width || 400);
  // THE SIDEBAR'S DURABLE CHOICE, at every width (PRD §8). theme-boot.js already painted the
  // first frame from its mirror; nav.rs is the truth, so the mirror is corrected to it and the
  // state is applied without the slide — a launch is not a gesture.
  sidebarHiddenPref = !!navPrefs.sidebar_collapsed;
  if (window.RichSidebarBoot) window.RichSidebarBoot.mirror(sidebarHiddenPref);
  applyBreakpoint();
  setRailOpenInstantly(!sidebarHiddenPref);

  await refreshNavigation();
  // WHETHER ANY OF HIS HISTORY DID NOT LOAD. Read before the conversation is opened, so
  // the sentence explaining why part of it is missing is on screen with the part that
  // survived, rather than arriving after he has already read what is there.
  await renderHistoryNotice();
  // WHERE ONBOARDING STANDS, read at the same moment and for the same reason: it is a
  // statement about the conversation below it, so it is on screen with what it is about
  // rather than arriving after he has already read what is there. It paints nothing until a
  // company is bound, which on a true first run is after the picker is answered — and
  // `chooseCompany`/`addCompany` call it again there.
  await renderFirstRunNotice();
  // WHICH COMPANY THIS COPY OF RICH IS FOR, read before the branch below, because the
  // branch below is where a launch that resolved none used to fall into the wrong arm.
  await refreshEntityChoice();
  // WHERE HIS MEMORY IS, read before the branch below for the same reason the company
  // choice is: this question comes FIRST when both are open, and the branch below must know
  // that so it holds the company question back instead of stacking a second dialog on it.
  await refreshMemory();
  // WHETHER VOICE IS EVEN OFFERED, asked here and NOT WAITED FOR. The answer can take minutes:
  // `voice_readiness` chooses the speech model by timing real decodes whenever this machine's
  // speeds are not cached yet (stt.rs `choose_model`; 14.3 s an utterance for large-v3-turbo in
  // the test guest, three tries, then small.en), which is the first launch with a new decoder or
  // a new model, an update among them. Waited for, it held this launch's landing back past the
  // engine install, and a message he sent after going in from the home screen was held with it
  // and then put back in his box, never sent (engine-update-walk.py walk10 and walk11,
  // 2026-11-14). Talk to Rich, the composer's placeholder and the tools note follow the answer
  // when it comes (`refreshVoiceReadiness`).
  refreshVoiceReadiness();
  // WHAT THIS MACHINE IS MISSING, read and asked FIRST when it is missing anything. The
  // order is not cosmetic: without a `claude` binary and an engine directory there is
  // nothing for a corpus to be read by and nothing for a company to be chosen for. One
  // dialog at a time — `closeSetupSheet` hands off to the memory question, which hands off
  // to the company question, so a fresh install answers all three, in order.
  await refreshSetup();
  // A RELAUNCH OPENS ON THE HOME SCREEN: every question of this start waits for him to go in
  // (`askStartupQuestionsOffHome`). The very first start asks them at once, as before.
  const startupWaits = (startupWaitsForHome = homeIsUp() && relaunched());
  const setupAsked = maybeAskAboutSetup();
  // The memory question is HELD, not skipped, when the setup sheet took the screen —
  // `closeSetupSheet` asks it the moment this one is answered.
  if (setupAsked) memoryQuestionDeferred = true;
  const memoryAsked = !setupAsked && maybeAskAboutMemory();

  // HAS HE ALREADY CHOSEN? Read synchronously, right here — see the block over `navTicket` for
  // the measurement this comes from.
  //
  // The first and third arms below are decisions about WHERE TO LAND, and a decision about
  // where to land is void once he has landed somewhere himself. The second arm is not: "which
  // company is this copy of RichOS for" is a question about what happens when he TYPES, and it
  // has to be asked whatever is on screen — skipping it would hand him an armed composer over
  // a company he never chose, which is the §21 leak that gate exists for. So it still runs, and
  // it is the same question he would have been asked had he pressed the row a second later.
  // The fallback read can itself straddle a conversation or company choice.
  const active = nothingChosen() ? (activeContext ? activeContext.thread_id : await invokeQuiet("active_thread")) : null;
  const chose = !nothingChosen();
  if (!chose && active && threadRow(active)) {
    // `restore: true` — see `openThread`. It carries the same rule a second time, on purpose.
    await openThread(active, { restore: true });
  } else if (entityChoice && !entityChoice.chosen) {
    // NO COMPANY IS SET — the state every double-clicked launch is in until he answers
    // once. Block the composer, render the control, and ask. `startNewThreadFlow()` below
    // is deliberately NOT this: it asks which company one THREAD is for and remembers
    // nothing, so on this launch it produced a dialog he would have been shown again every
    // time he opened the app, over a composer that could not send.
    //
    // Unless the memory question is already on screen: `closeMemorySetup` asks this one the
    // moment that one is answered, so a fresh install answers both, in order, one dialog at
    // a time.
    if (startupWaits || setupAsked || memoryAsked) companyQuestionDeferred = true;
    else requireCompanyChoice();
  } else if (!chose && navTree.groups.length && needsLaunchChat()) {
    if (startupWaits) pickerAfterHome = true;
    else startNewThreadFlow();
  }
  if (startupWaits) askStartupQuestionsOffHome();
  // A pending company question owns the queue through its answer or
  // cancellation. Setup blocks and a launch without a destination fail closed.
  launchLanded = true;
  if (!launchCreating && !launchNeedsCompany && !pickerAfterHome) cancelLaunchSends();
  // WHAT IS RUNNING RIGHT NOW, read from the backend rather than assumed from the absence
  // of events. A webview reload does not restart the Rust side, so a turn can be mid-flight
  // with this script one second old; without this the row renders "Status unavailable" and
  // the stop control never arms. `running_turn` is the control's mirror of the spine's own
  // `turn_in_progress`, written at the same durable points — not an inference from silence.
  await hydrateRunningTurn();
  renderRail();
  syncComposerMode();
  // FOCUS GOES TO THE COMPOSER UNLESS SOMETHING IS ASKING HIM A QUESTION.
  //
  // This line was unconditional, and it is half of why the entity picker did not save the
  // double-clicked launch: `startNewThreadFlow()` opens the dialog and focuses its first
  // row, and then this ran and took focus straight back. Measured on a real Finder launch
  // of the f44f89a bundle — the picker was open on screen, `AXFocusedUIElement` was the
  // composer behind it, and the sentence typed into it was refused.
  // The memory dialog is in this condition for exactly the reason the picker is: it is a
  // question, and taking focus off a question to put it on a composer behind that question
  // is the measured defect this line already carries the scar of.
  //
  // ...AND IT WAS A LIST OF TWO, WHICH IS WHY IT HAPPENED A THIRD TIME. The condition named
  // `#entity-picker` and `#memory-setup` and not `#setup-sheet`, so the ENGINE OFFER — the
  // one question a customer's Mac is asked before it can do anything at all — was the third
  // dialog this line took focus off. Ray, candidate .16, `esc-20260919T171553Z-e42d1166`:
  // the sheet on screen and `AXFocusedUIElement` reading `text area Message to Rich`.
  //
  // MEASURED HERE, under WebKit, with the bridge costing a task per command the way a real
  // IPC round trip does: `home.js`'s give-way hands focus to `#setup-go` at t=252 ms and
  // this line takes it to `#input` at t=304 ms — 52 ms later, and last, so it wins.
  //
  // SO THE CONDITION IS DERIVED AND NOT LISTED, from the same enumeration the Escape rule
  // uses (`openPopups`, and `escape.js` refuses a structurally-a-popup element that declares
  // no dismissal). "Something is asking him a question" IS "a popup is on screen" — there is
  // no third thing — and a dialog written next month is in this condition the day it is
  // written, with nothing for its author to remember. Measured empty at boot on the ordinary
  // launch, so the composer is still focused for every CEO who is not being asked anything.
  if (!openPopups().length) inputEl.focus();
}

async function afterStartup() {
  openNotificationChat();
  // The Mac resources square starts reading the sampler only now (round 47, `resources.js`),
  // so that read is never on the launch path. A square whose script has not run yet starts
  // itself when it does.
  if (window.RichResources) window.RichResources.start();
  else window.__richosResourcesReady = true;
  // The correction badge, read at launch and LAST. A proposal the CEO has not answered
  // survives a crash, a rotation and a relaunch by design (`correction.rs`'s fsync'd log),
  // so the count is re-read on the way up rather than inferred from this session's events —
  // but six commands' worth of reads must not stand between him and a focused composer, so
  // it happens after the app is usable.
  await refreshDesk();
  // The splash's durable bookkeeping, dead last on purpose: it affects nothing the CEO can
  // see this launch, and it may not stand between him and a focused composer.
  noteSplashShown();
  // The launch record, beside them and dead last for the same reason: it changes nothing
  // the CEO can see this launch.
  readLaunchRecord();
  // The retention window, beside them and for the same reason: it changes nothing the CEO
  // can see this launch, and it must not stand between him and a focused composer. Read
  // rather than cached — see the block comment over `renderRetention`.
  syncRetentionFromBackend();
}

async function hydrateRunningTurn() {
  // A completion or supersession while the snapshot crosses the bridge wins.
  const changed = new Set();
  eventsDuringHydration = changed;
  const turns = await invokeQuiet("running_turn");
  eventsDuringHydration = null;
  if (!Array.isArray(turns)) return;
  for (const running of turns) {
    if (changed.has(running.turnId)) continue;
    sessionLiveTurns.set(running.turnId, {
      threadId: running.threadId,
      startedAt: typeof running.startedAt === "number" ? running.startedAt : null,
    });
  }
  if (turns.some(turn => turn.threadId === timelineModel.threadId)) {
    reviveLiveTurns();
    scheduleRender();
  }
}

window.RichProfile.init({
  model: () => MODEL_NAME[activeFablePeriod(fableQuota) ? "opus" : modelSaved.rich],
  launchState: () => Bridge.invoke("launch_state", { utcOffsetMinutes: -new Date().getTimezoneOffset() }),
  work: () => allRows().filter((row) => !row.archived).flatMap((row) => {
    const state = statusFor(row)?.key;
    return state === "working" || state === "stopped" ? [{ id: row.id, title: row.display_title, state }] : [];
  }).slice(0, 3),
  openChat: openThread,
  closeOtherPanes: () => {
    if (window.RichOutput.isOpen()) window.RichOutput.close({ keepFocus: true });
    closeSlideOver();
    closeWorkerInspector();
  },
});

const initialized = init();
// Both handoff paths wait for the setup answer and the rest of initialization.
window.RichSplash?.watchInitialization?.(initialized);
void initialized.then(() => {
  if (window.RichSplash) window.RichSplash.yieldNow("app-ready");
  return afterStartup();
}, () => { /* The native loading screen offers a restart if initialization fails. */ });

if (IS_MAC && !Bridge.isMock) {
  async function consumeFinderServiceQuery() {
    await initialized;
    const query = await invokeQuiet("finder_take_service_query");
    if (typeof query !== "string") return;
    openSearch();
    searchInputEl.value = query;
    searchInputEl.dispatchEvent(new Event("input"));
  }
  void Promise.resolve(Bridge.listen("rich://finder-service", consumeFinderServiceQuery))
    .then(consumeFinderServiceQuery).catch(() => {});
}

// Feature windows return to the existing Settings and report surfaces.
Bridge.listen("rich://cleaner-download", ({ payload }) => window.RichFiles.downloading(payload.id));
Bridge.listen("rich://cleaner-settings", ({payload}) => {
  if(payload.surface === "accounts") window.RichAccounts?.open();
  else if(payload.surface === "scribe") window.RichDictation?.open();
  else if(payload.surface === "bug" || payload.surface === "idea") {
    window.RichSettings.openMenu();
    document.getElementById(payload.surface === "idea" ? "idea-btn" : "bug-btn")?.click();
  }
});
