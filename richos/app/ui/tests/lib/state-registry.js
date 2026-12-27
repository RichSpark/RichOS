// THE CLASSIFICATION. One row per user-visible state string, and the source is the
// authority over it — not the other way round.
//
// THE RULE THIS SERVES
// ====================
//   A state the user could change must be rendered together with the control that changes
//   it. A state change requiring a human action is not a status, it is a request.
//
// HOW THIS FILE IS KEPT HONEST
// ============================
// `lib/state-strings.js` scrapes the shipped source and produces the inventory. This file
// annotates it. `affordances.js` asserts the two sets are EQUAL — a string added to ANY
// shipped UI file, to the Tauri command layer or to a `ceo_message()` and not classified
// here fails the suite, and a row here whose string no longer exists in the product fails it
// too. There is no way to add a state and quietly skip the question.
//
// "ANY SHIPPED UI FILE" IS NEW WORDING AND IT USED TO BE A LIE. This sentence read
// "index.html, main.js, timeline.js" until 2026-09-05, and so did the scraper — three files
// against nine `<script src>` tags. `lib/ui-sources.js` derives the list from the tree now;
// the 55 rows that arrived the day it landed are grouped at the bottom of this file under
// the heading that says which surfaces had no gate over them.
//
// This file is therefore a list, and a list is the thing this whole sequence has been
// burned by eleven times. The difference is that nothing READS this list as an inventory:
// the inventory is derived, every run, and this file is checked against it. A list that is
// verified against a derivation is an annotation. A list that IS the derivation is a defect
// waiting for its first drift.
//
// IT LIVES IN `lib/` FOR A SMALL, EXACT REASON. `run.js` discovers suites as "every .js
// file in tests/ that is not run.js", and `lib/` is where it expects shared harness code
// rather than suites. A data module sitting in tests/ would be spawned as a suite, exit 0
// having asserted nothing, and be counted in "N suites passed" — a reassuring fraction over
// a file that tests nothing, which is the exact shape of every defect above.
//
// THE BUCKETS
// ===========
// The three the rule needs:
//
//   ACTIONABLE          the user could change this. MUST name a `control`: a selector for a
//                       button, field or row that is present, visible and enabled in the
//                       same view when the state renders. A doc link is not a control.
//   NEEDS-SOMEONE-ELSE  he cannot fix it; somebody can. MUST either name a party in the
//                       text itself (checked by regex — a future edit that deletes the
//                       party fails the suite) or carry `explainedBy`, pointing at the
//                       state in the same view that names it.
//   INFORMATIONAL       genuinely nothing to do. MUST NOT read as a request: no imperative
//                       aimed at the reader.
//
// And three that exist because the scrape returns strings, not states, and pretending
// otherwise would force a clean split the material does not have:
//
//   CONTROL       the string IS a control's label or accessible name. It is an affordance,
//                 not a state that needs one.
//   FRAGMENT      a piece of a composed sentence that never renders on its own (blind spot
//                 B1). Classified against the sentence it belongs to.
//   UNREACHABLE   present in source, and no path in the shipped UI reaches it. The reason
//                 is stated per row and is a claim someone can check.
//   NOT-RENDERED  a literal the prose filter caught that never reaches the DOM at all.
//
// WHERE A STATE IS TWO THINGS AT ONCE, both are said in `why` rather than forced into one
// bucket. The §21 unbound screen is the clearest case: the binding needs an operator
// (NEEDS-SOMEONE-ELSE) and starting fresh elsewhere is entirely the CEO's (ACTIONABLE), so
// it is classified by the thing the CEO cannot do and carries the control for the thing he
// can.

"use strict";

module.exports = [
  { s: "button, label, input, select, textarea, a, summary, [role=button], [role=option], [role=listitem][tabindex], [role=menuitem], [role=tab], [role=switch], [contenteditable=true], .tl-rfile, .yf-item, .ef-steps, #bp-calendar-row, #cx-name, #home-door-cap, #home-overlay", c: "NOT-RENDERED", why: "Selector for the control that owns a press during a redraw." },
  { s: ", click observed", c: "NOT-RENDERED", why: "Local support detail when a native click reached the pressed control." },
  { s: ", no matching click observed", c: "NOT-RENDERED", why: "Local support detail for a press that ended without a matching click, including cancellation." },
  // Chat list and reminder actions.
  { s: "Bring back later…", c: "CONTROL", why: "Opens the three reminder presets and the custom time picker." },
  { s: "Bring back now", c: "CONTROL", why: "Returns a chat from Later without waiting for its scheduled time." },
  { s: "Bring it back then", c: "CONTROL", why: "Saves the day and time selected in the custom picker." },
  {"s": "Ask a follow-up", "c": "CONTROL", "why": "Returns to the original composer."},
  {"s": "Take me there", "c": "CONTROL", "why": "Scrolls the setting back into view."},
  {"s": "That control isn’t available here.", "c": "INFORMATIONAL", "why": "No unique available setting can be shown."},
  {"s": "is further down.", "c": "ACTIONABLE", "why": "The docked guide offers to scroll back to the control.", "control": ".vision-note button", "fixture": null},
  {"s": "is further up.", "c": "ACTIONABLE", "why": "The docked guide offers to scroll back to the control.", "control": ".vision-note button", "fixture": null},
  {"s": "now. You switched it.", "c": "INFORMATIONAL", "why": "Announces the observed state after switching."},
  { s: "Bring this back", c: "INFORMATIONAL", why: "Names the section that contains the reminder time choices." },
  { s: "Choose a future time in the next seven days", c: "ACTIONABLE", control: ".chat-later-item", fixture: null, why: "The reminder menu stays open if the time becomes invalid, with alternative presets and the picker." },
  { s: "Choose a future time.", c: "ACTIONABLE", control: ".chat-later-item", fixture: null, why: "If the clock passes the picked time, the menu stays open so the user can choose again." },
  { s: "Continues by itself at about", c: "FRAGMENT", why: "Introduces the observed quota resume time in the conversation." },
  { s: "Continues by itself when usage is available. Nothing is lost.", c: "INFORMATIONAL", why: "Work is paused on a real quota hold with no known reset time." },
  { s: "It was running when RichOS restarted.", c: "INFORMATIONAL", why: "Explains that the saved request is resuming automatically." },
  { s: "It continues when you write in this chat.", c: "INFORMATIONAL", why: "Work the app's end cut off is paused (chat_list.rs cut_off): it carries on with his next message in this chat, not when usage is available. It states when, and asks nothing." },
  { s: "Continues when you write", c: "INFORMATIONAL", why: "The Technical view detail of a chat whose cut-off work is paused (chat_list.rs CUT_OFF_DETAIL)." },
  { s: "Mark as read", c: "CONTROL", why: "Clears the durable New mark from the chat row." },
  { s: "Mark as unread", c: "CONTROL", why: "Saves a durable unread mark from the chat row menu." },
  { s: "Pick a time…", c: "CONTROL", why: "Discloses the custom date and time choices." },
  { s: "Play a sound for notifications and question answers", c: "INFORMATIONAL", why: "Describes which sounds the neighboring Settings switch controls." },
  {"s": "Capture the next step…", "c": "CONTROL", "why": "Starts a fresh RichGlance capture."},
  {"s": "I couldn’t confirm the exact words on the picture you sent.", "c": "ACTIONABLE", "why": "A fresh crop can identify the text.", "control": ".vision-copy button", "fixture": null},
  {"s": "On the picture you sent. I can’t see changes in the other app.", "c": "INFORMATIONAL", "why": "Limits the scope of the annotation to a still."},
  {"s": "On this capture ·", "c": "INFORMATIONAL", "why": "Times the sent capture."},
  {"s": "RichGlance could not open.", "c": "ACTIONABLE", "why": "The same button can start RichGlance again.", "control": ".vision-copy button", "fixture": null},
  {"s": "Two places match. Which one did you mean?", "c": "ACTIONABLE", "why": "The numbered buttons resolve the ambiguity.", "control": ".vision-copy p button", "fixture": null},
  {"s":"Send shares your message and pictures with","c":"ACTIONABLE","why":"The composer shows the recipient before Send beside each staged picture’s preview and removal actions.","control":".vision-inspect","fixture":null},
  {"s":"couldn’t be previewed. Remove it and attach a fresh picture.","c":"ACTIONABLE","why":"The picture remains on this draft, with a button to remove it.","control":".attach-remove","fixture":null},
  {"s":"Capture a window…","c":"CONTROL","why":"Opens the ordinary RichGlance picker after a press in the answer."},
  {"s":"I can’t identify the same draft now. Check TextEdit.","c":"INFORMATIONAL","why":"Reports loss of exact document identity. The result stays in the chat and the app cannot safely bring another document forward."},
  {"s": "RichVision \u00b7 Esc interrupts. Press twice within one second to stop all visual work.", "c": "ACTIONABLE", "why": "The live conversation can stop the current visual task locally.", "control": ".vision-stop", "fixture": null},
  {"s": "Use the floating Stop button or press Esc.", "c": "ACTIONABLE", "why": "The live conversation can stop the current visual task locally.", "control": ".vision-stop", "fixture": null},
  {"s": "Canceled. No chart shared or draft started.", "c": "INFORMATIONAL", "why": "The permission card offers settings where appropriate. This receipt only records that no chart left the Mac and no draft was started."},
  {"s": "TextEdit Automation access is off. No chart shared or draft started.", "c": "INFORMATIONAL", "why": "The permission card offers settings where appropriate. This receipt only records that no chart left the Mac and no draft was started."},
  {"s": "I stopped before entering either value. Check the record before trying again.", "c": "INFORMATIONAL", "why": "The operation has ended. Reports the verified changes and any values left alone in the browser."},
  {"s": "I verified the first change and stopped before entering the second.", "c": "INFORMATIONAL", "why": "The operation has ended. Reports the verified changes and any values left alone in the browser."},
  {"s": "I verified the first change. The second field changed on the page, so I left it alone.", "c": "INFORMATIONAL", "why": "The operation has ended. Reports the verified changes and any values left alone in the browser."},
  { s: "Since you were last here", c: "INFORMATIONAL", why: "Marks the first unread activity in the conversation." },
  {"s": "Stopped before editing.", "c": "INFORMATIONAL", "why": "Reports what was attempted and which values to inspect in the original browser."},
  {"s": "Send the corrected request. I haven’t entered either value.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The same conversation accepts a corrected instruction after reviewing the fields or permissions."},
  {"s": "Name the record, both fields and their old and new values in one message.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The same conversation accepts a corrected instruction after reviewing the fields or permissions."},
  {"s": "I verified the first field. Check the second before continuing.", "c": "INFORMATIONAL", "why": "Reports what was attempted and which values to inspect in the original browser."},
  {"s": "I haven’t entered either value.", "c": "INFORMATIONAL", "why": "Reports what was attempted and which values to inspect in the original browser."},
  {"s": "I couldn’t start the review. Finish other visual work and check Accessibility for RichOS.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The same conversation accepts a corrected instruction after reviewing the fields or permissions."},
  {"s": "Check the first field. I couldn’t verify its new value. I didn’t touch the second.", "c": "INFORMATIONAL", "why": "Reports what was attempted and which values to inspect in the original browser."},
  {"s": "Change the request or select a different chart. No draft was started.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  {"s": "No chart shared. Finish any other visual task and check the permissions for RichOS. Choose the chart again when you’re ready.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  {"s": "I couldn’t prepare Claude for that chart. Check your account and try again.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  {"s": "I stopped before creating a draft. Select the chart again when you’re ready.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  {"s": "No chart shared. Bring a secure Safari or Chrome page forward and select just the chart and its labels.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  {"s": "Open TextEdit and close any dialogs, then select the chart again. No draft was started.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The original chat composer remains available to revise the request or retry after checking the named app."},
  { s: "Team · running", c: "INFORMATIONAL", why: "Reports confirmed assignment activity in the chat list." },
  { s: "This chat could not be found", c: "INFORMATIONAL", why: "Reports that the requested chat ceased to exist while its menu was open." },
  { s: "This setting could not be saved.", c: "ACTIONABLE", control: ".chat-notification-switch", fixture: null, why: "The switch restores its saved state and remains available beside the message." },
  { s: "This time could not be saved.", c: "ACTIONABLE", control: ".chat-later-item", fixture: null, why: "The menu remains open and the time choices can be used again." },
  { s: "Unknown chat-list action", c: "UNREACHABLE", why: "The desktop sends only the named read, unread and reminder actions." },
  { s: "When RichOS is in the background", c: "INFORMATIONAL", why: "Describes when the neighboring Mac notifications switch applies." },
  { s: "Your team is working on this", c: "INFORMATIONAL", why: "Shows current team activity and the age of its assignment." },
  { s: "RichOS can't confirm its current status.", c: "INFORMATIONAL", why: "A saved assignment has no confirmed current activity or outcome." },
  { s: "open failed with {status}", c: "NOT-RENDERED", why: "The update helper logs a refused LaunchServices request before retrying the installed executable directly." },
  // RichFinder saved view activation.
  { s: "This saved view could not open.", c: "ACTIONABLE", control: "button[data-key^='saved-view:']", why: "The saved view result stays visible and enabled for a retry, as checked by search-documents.js." },
  { s: "Saved view is unavailable.", c: "NOT-RENDERED", why: "The open command rejects a stale or invalid view ID. RichFinder displays its own message on the result." },
  { s: "This build does not contain RichDesktop.", c: "NOT-RENDERED", why: "A missing companion rejects the command. RichFinder substitutes its result message and the native menu does not display the error." },
  { s: "RichDesktop could not open.", c: "ACTIONABLE", control: "#dp-open, #dp-settings", why: "The page shows the launch error and leaves both opening actions available." },
  { s: "RichDesktop could not open the saved view.", c: "NOT-RENDERED", why: "The activation command returns this error to RichFinder, which displays only its own result message." },
  // RichDesktop's navigation rail page.
  {"s": "Put windows together and return to the work you need", "c": "INFORMATIONAL", "why": "Introduces the window tools on the RichDesktop page."},
  {"s": "Start with two open windows.", "c": "INFORMATIONAL", "why": "Introduces the docking gesture with two documents."},
  {"s": "Drag one by its title bar to an edge picture on the other. When the outline looks right, let go. Drag their shared edge to resize both. The handle above them moves the pair.", "c": "INFORMATIONAL", "why": "Explains the native docking gesture, shared edge and move handle."},
  {"s": "Step out to see your desk in miniature. Drag across the windows you want and let go to work in them together.", "c": "INFORMATIONAL", "why": "Explains how to select documents on the small desktop."},
  {"s": "In Overview, point at Desktop or a workspace and roll the wheel in to enter it.", "c": "INFORMATIONAL", "why": "Explains how the pointer selects the destination of a wheel gesture."},
  {"s": "to name a view and keep its layout. Find it again with", "c": "FRAGMENT", "why": "Connects the shortcuts for saving and reopening a view."},
  {"s": "Undo beside the Dock reverses a layout change.", "c": "INFORMATIONAL", "why": "Identifies the layout Undo control beside the Dock."},
  {"s": "returns to Desktop. Your documents stay open.", "c": "FRAGMENT", "why": "Completes the Desktop shortcut explanation."},
  {"s": "Set up Accessibility, turn docking on or off and check shortcuts.", "c": "INFORMATIONAL", "why": "Describes the adjacent RichDesktop Settings button."},
  {"s": "Sweep to focus", "c": "INFORMATIONAL", "why": "Names the sweep capability described beside the icon."},
  {"s": "A map of your work", "c": "INFORMATIONAL", "why": "Names the Overview feature."},
  {"s": "Always a way back", "c": "INFORMATIONAL", "why": "Names the escape and Desktop shortcuts described below it."},
  {"s": "Off. Runs only while RichOS is open.", "c": "ACTIONABLE", "why": "The adjacent switch enables independent running.", "control": "#sw-always"},
  {"s": "On. Keeps running when RichOS is quit.", "c": "ACTIONABLE", "why": "The adjacent switch returns RichDesktop to running with RichOS.", "control": "#sw-always"},
  {"s": "Start at login", "c": "CONTROL", "why": "Controls RichDesktop's macOS login item."},
  {"s": "Off. Turns on with Always on.", "c": "ACTIONABLE", "why": "Either switch can enable the login item.", "control": "#sw-always, #sw-login"},
  {"s": "Off. After a restart, starts with RichOS.", "c": "ACTIONABLE", "why": "The adjacent Start at login switch restores the login item.", "control": "#sw-login"},
  {"s": "On. Starts when you log in to your Mac.", "c": "ACTIONABLE", "why": "The adjacent switch can disable login while Always on stays enabled.", "control": "#sw-login"},
  {"s": "Allow RichDesktop in System Settings under Login Items.", "c": "ACTIONABLE", "why": "The pending Start at login switch opens the macOS Login Items pane.", "control": "#sw-login"},
  {"s": "How far the wheel turns before RichDesktop steps in or out.", "c": "INFORMATIONAL", "why": "Explains the sensitivity choices underneath."},
  {"s": "Reverse wheel direction", "c": "CONTROL", "why": "Switches the direction that steps into the native canvas."},
  {"s": "Roll the wheel away from you to step in.", "c": "ACTIONABLE", "why": "The switch beside the description reverses this direction.", "control": "#sw-rev"},
  {"s": "Roll the wheel toward you to step in.", "c": "ACTIONABLE", "why": "The switch beside the description reverses this direction.", "control": "#sw-rev"},
  {"s": "Show button names", "c": "CONTROL", "why": "Toggles panel button names."},
  {"s": "The names under the buttons on the panels beside the Dock.", "c": "INFORMATIONAL", "why": "Identifies the names that this switch affects."},
  {"s": "The panels beside the Dock let your wallpaper show through.", "c": "INFORMATIONAL", "why": "Describes the effect of enabling See-through panels."},
  {"s": "RichDesktop is unavailable in this window.", "c": "UNREACHABLE", "why": "The RichDesktop rail page invokes the opener only from the main window."},
  {"s": "RichDesktop settings are unavailable in this window.", "c": "UNREACHABLE", "why": "The RichDesktop rail page invokes the settings bridge only from the main window."},
  {"s": "RichDesktop settings could not be saved.", "c": "ACTIONABLE", "why": "The controls keep their last confirmed values and can retry the change.", "control": "#richdesktop-page [data-dp-setting], #richdesktop-page [data-sens]"},
  // Optional RichGlance global capture shortcut.
  { s: "RichGlance could not open Capture Settings.", c: "ACTIONABLE", control: "#gp-background-settings, #richglance-background-settings", why: "The Capture Settings button remains available for a retry." },
  { s: "RichGlance Capture could not read its settings.", c: "ACTIONABLE", control: "#gp-shortcut, #richglance-capture-on", why: "The shortcut switch remains available when a settings command returns an error." },
  {"s":"Off. Turn on to keep screenshots and editable marks for seven days.","c":"ACTIONABLE","why":"The switch in the same card enables local capture history.","control":"#richglance-history"},
  {"s":"On. Originals and editable marks stay on this Mac for seven days.","c":"ACTIONABLE","why":"The switch in the same card offers to turn history off and delete it.","control":"#richglance-history","fixture":"richglance-shortcut-collision"},
  { s: "Off. Turn on to keep screenshots and editable marks until you delete them.", c: "ACTIONABLE", control: "#richglance-history", why: "The history switch keeps future captures according to the chosen retention policy." },
  { s: "On. Originals and editable marks stay on this Mac until you delete them.", c: "ACTIONABLE", control: "#richglance-history", why: "The adjacent history switch offers to turn history off and delete the retained originals and marks." },
  {"s":"RichGlance settings are available on macOS.","c":"UNREACHABLE","why":"The RichGlance Settings sheet is only registered when the macOS shortcut backend is available."},
  {"s":"RichGlance settings folder is inaccessible","c":"INFORMATIONAL","why":"Reports a filesystem access problem opening the private settings directory."},
  {"s":"<section class=\"overlay-panel dict-panel\" role=\"dialog\" aria-labelledby=\"richglance-capture-title\"> <header class=\"dict-heading\"> <div> <p class=\"dict-eyebrow\">Settings</p> <h2 id=\"richglance-capture-title\" class=\"app-title app-title--sheet\"><img class=\"app-title-icon\" src=\"assets/app-icons/richglance-128.png\" alt=\"\" /><span class=\"app-title-name\">RichGlance</span></h2> <p class=\"rf-hint\">Capture, mark up and share screenshots.</p> </div> <button class=\"dict-close\" type=\"button\" aria-label=\"Close RichGlance settings\">×</button> </header> <div class=\"dict-body\"> <div class=\"dict-card\"> <span class=\"dict-spine\"></span> <div class=\"dict-card-main\"> <h3 class=\"dict-card-title\">Capture from any app</h3> <p class=\"dict-card-sub\" id=\"richglance-capture-summary\" aria-live=\"polite\"></p> </div> <button class=\"dict-switch\" role=\"switch\" type=\"button\" id=\"richglance-capture-on\" aria-label=\"Capture from any app\"></button> </div> <p class=\"dict-copy-note\"><span>Manage background capture and the menu bar in Capture Settings.</span></p> <button type=\"button\" class=\"dict-btn\" id=\"richglance-background-settings\">Capture Settings…</button> <section class=\"dict-sec\" id=\"richglance-capture-fields\"> <div class=\"dict-sec-h\"><h4 class=\"dict-sec-t\">Your shortcut</h4><span class=\"dict-saved\" role=\"status\" hidden>Saved.</span></div> <div class=\"dict-key-row\"> <div class=\"dict-keys\" id=\"richglance-capture-keys\" aria-hidden=\"true\"></div> <p class=\"dict-key-say is-soft\" id=\"richglance-capture-key-hint\" aria-live=\"polite\"></p> <button class=\"dict-btn\" type=\"button\" id=\"richglance-capture-record\"></button> </div> </section> <p class=\"dict-key-err\" id=\"richglance-capture-feedback\" role=\"alert\"></p> <section class=\"dict-card\" aria-labelledby=\"richglance-after-title\"> <span class=\"dict-spine\"></span> <div class=\"dict-card-main\"> <h3 class=\"dict-card-title\" id=\"richglance-after-title\">After a capture</h3> <p class=\"dict-card-sub\">Choose what Return does after you select a target.</p> <div class=\"richglance-workflow-actions\"> <button class=\"dict-btn\" type=\"button\" id=\"richglance-copy\" aria-pressed=\"true\">Copy Image</button> <button class=\"dict-btn\" type=\"button\" id=\"richglance-open-editor\" aria-pressed=\"false\">Open in Editor</button> </div> </div> </section> <section class=\"dict-card\" aria-labelledby=\"richglance-history-title\"> <span class=\"dict-spine\"></span> <div class=\"dict-card-main\"> <h3 class=\"dict-card-title\" id=\"richglance-history-title\">Recent Captures</h3> <p class=\"dict-card-sub\" id=\"richglance-history-summary\"></p> </div> <button class=\"dict-switch\" role=\"switch\" type=\"button\" id=\"richglance-history\" aria-label=\"Show Recent Captures\"></button> </section> <section class=\"dict-sec\" id=\"richglance-history-confirm\" hidden> <p class=\"dict-card-sub\">Turning off Recent Captures deletes the originals and editable marks it kept on this Mac.</p> <div class=\"richglance-workflow-actions\"> <button class=\"dict-btn\" type=\"button\" id=\"richglance-keep-history\">Cancel</button> <button class=\"dict-btn\" type=\"button\" id=\"richglance-remove-history\">Turn Off and Delete</button> </div> </section> <p class=\"dict-card-sub\" id=\"richglance-workflow-feedback\" role=\"status\"></p> </div> </section>","c":"NOT-RENDERED","why":"The Settings panel's HTML template is parsed as markup. Its controls and live states are classified separately."},
  {"s":"Cancel recording a capture shortcut","c":"CONTROL","why":"The recording button's accessible name while it listens."},
  {"s":"Change capture shortcut","c":"CONTROL","why":"The shortcut picker button's accessible name."},
  {"s":"Off. Capture… is always in RichGlance’s File menu.","c":"ACTIONABLE","why":"The switch can enable capture while the standalone File menu remains usable.","control":"#richglance-capture-on","fixture":"richglance-shortcut-collision"},
  {"s":"On. Press in any app to start a capture.","c":"FRAGMENT","why":"The normalized template omits the actual key combination between Press and in any app."},
  {"s":"Press the new shortcut. Esc to cancel.","c":"ACTIONABLE","why":"The focused Change button listens to keys and becomes Cancel while recording.","control":"#richglance-capture-record"},
  {"s":"RichGlance is unavailable","c":"NOT-RENDERED","why":"An internal launcher error replaced by the generic native log entry."},
  {"s":"Shortcut unavailable. Choose another combination.","c":"ACTIONABLE","why":"The recorded shortcut is occupied and the picker remains enabled beside it.","control":"#richglance-capture-record"},
  {"s":"Starts a capture on the display under your pointer.","c":"INFORMATIONAL","why":"Explains where a registered shortcut opens the overlay."},
  {"s":"The RichGlance app could not be found in this installation.","c":"INFORMATIONAL","why":"A nested app that was present when Settings opened is now missing; the attempted change installs nothing."},
  {"s":"The RichGlance shortcut is available on macOS.","c":"NOT-RENDERED","why":"On other platforms status hides the shortcut controls, so the configure result is not reached by the UI."},
  {"s":"Use two or more modifiers and a letter or number.","c":"ACTIONABLE","why":"The nearby picker continues to accept a valid combination.","control":"#richglance-capture-record"},
  {"s":"Used when Capture from any app is on.","c":"INFORMATIONAL","why":"Clarifies that editing the saved chord alone does not register a global shortcut."},
  {"s":"capture request folder is not private","c":"NOT-RENDERED","why":"An internal permission check reported as a generic native launch failure."},
  {"s":"home directory is unavailable","c":"NOT-RENDERED","why":"An internal filesystem error reported as a generic native launch failure."},
  {"s":"account home directory is unavailable","c":"NOT-RENDERED","why":"The capture bridge handles this account lookup failure and shows its generic launch error with the retry control."},
  {"s":"macOS could not open RichGlance","c":"NOT-RENDERED","why":"An internal Launch Services failure reported as a generic native log entry."},

  // RichPass page, round 65.1.
  {"s": "Safer Than Any Password Manager", "c": "INFORMATIONAL", "why": "The RichPass page's lede: what RichPass is. Nothing to do."},
  {"s": "RichPass is a smart and secure way to instantly re-generate unbreakable passwords from scratch", "c": "FRAGMENT", "why": "The opening description continues in the italic and bold spans."},
  {"s": "without saving any", "c": "FRAGMENT", "why": "Italic emphasis within the RichPass description."},
  {"s": "never saves generated passwords!", "c": "FRAGMENT", "why": "Bold emphasis within the RichPass description."},
  {"s": "Its open-source code is easy to read for humans and AI. Easy to trust and verify.", "c": "INFORMATIONAL", "why": "Describes the inspectable source."},
  {"s": "No cloud account. No password vault to steal.", "c": "INFORMATIONAL", "why": "Describes the offline design."},
  {"s": "Want a better way to manage unbreakable passwords? Use RichPass and leave \"vaults\" and password managers to everyone else. More info:", "c": "FRAGMENT", "why": "Ends with the adjacent Why & How control in the same paragraph."},
  {"s": "Why &amp; How", "c": "CONTROL", "why": "Opens the fixed public RichPass source folder through the native opener."},
  {"s": "RichPass.html · free · open-source · one file", "c": "INFORMATIONAL", "why": "The caption beside Download RichPass: what the download is."},
  {"s": "Works offline, in your browser", "c": "INFORMATIONAL", "why": "A fact's heading on the RichPass page."},
  {"s": "RichPass is one file, RichPass.html. Open it in Safari, Chrome or Firefox. That's it.", "c": "INFORMATIONAL", "why": "A fact on the RichPass page: where RichPass runs. It describes the file; it asks nothing of the reader here."},
  {"s": "Your master pass is encrypted in browser tab session. So RichPass is always ready.", "c": "INFORMATIONAL", "why": "A fact on the RichPass page explaining tab-session continuity."},
  {"s": "Ready when you return", "c": "INFORMATIONAL", "why": "The RichPass fact heading describes its tab-session continuity."},
  {"s": "Re-generate instead of saving", "c": "INFORMATIONAL", "why": "A fact's heading on the RichPass page."},
  {"s": "World's best tool for the job (Argon2id) re-generates unbreakable passwords every time.", "c": "INFORMATIONAL", "why": "A fact on the RichPass page: the password is derived, not stored."},
  {"s": "Protect my RichPass", "c": "CONTROL", "why": "The accessible name of the protection switch (#rp-switch)."},
  {"s": "While RichOS is open, it will watch your copy of RichPass. To protect against tampering. If anything changes, renames or removes it, RichOS will put back the exact original.", "c": "INFORMATIONAL", "why": "What the protection does, under its switch."},
  {"s": "Save RichPass and protect it…", "c": "CONTROL", "why": "The button that saves the verified copy and asks the native protection question (richpass_save, protect true)."},
  {"s": "Choose an existing file…", "c": "CONTROL", "why": "The button that protects a RichPass.html already on this Mac (richpass_choose)."},
  {"s": "Automatic protection is unavailable on this Mac. Download RichPass to keep a copy you open yourself.", "c": "ACTIONABLE", "control": "#rp-download", "why": "Shown where the watcher is unsupported; Download RichPass on the same page saves the bundled verified copy."},
  {"s": "Restoring the verified copy", "c": "INFORMATIONAL", "why": "The protection state while a verified replacement is underway: progress, not a request."},
  {"s": "Waiting for its folder", "c": "ACTIONABLE", "control": "#rp-on [data-rp=\"check\"]", "why": "The protected file's folder is unavailable; the path stays shown and Check now on the same card retries once it is back."},
  {"s": "Your protected copy is in", "c": "FRAGMENT", "why": "The start of \"Your protected copy is in <folder>.\" beside Show in Finder once a copy is protected; the folder name completes it."},
  {"s":"The file operation failed. Check free space and folder permissions, then repeat the Save or Protect action.","c":"ACTIONABLE","control":"[data-richpass=\"save\"], [data-richpass=\"save-protect\"]","fixture":null,"why":"A failed manual Save/Protect operation leaves those actual controls available. It asks to repeat that operation after addressing space/permissions rather than offering Check now with no enrolled path."},
  // RichPass: source inspection, explicit file ownership and honest recovery. Native-only
  // controls remain subject to the signed-app acceptance gates; renderer controls are tested.
  {"s": "<section class=\"dict-sec\"><h3 class=\"dict-sec-t\"></h3> <p role=\"status\"></p> </section><section class=\"dict-sec\"><h3 class=\"dict-sec-t\">Use RichPass independently</h3><p>Save the self-contained HTML file and open it in your browser. It works without RichOS or an internet connection.</p></section> <p id=\"richpass-error\" role=\"alert\" hidden></p>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner. It is parsed as markup, never displayed as this literal. The RichPass renderer suite exercises its Save, Protect, Check and Stop controls."},
  {"s": "<section class=\"overlay-panel dict-panel\"><header class=\"dict-heading\"><h2 id=\"richpass-title\">RichPass</h2><button class=\"dict-close\" type=\"button\" data-richpass=\"close\" aria-label=\"Close RichPass\">×</button></header><div class=\"dict-body\"><div class=\"dict-col\"></div><aside class=\"dict-how\"><h3>Your passwords stay in RichPass</h3><p>Enter your master passphrase only in the standalone HTML file. RichOS never asks for it.</p><h3>One protected location</h3><p>After you confirm the exact location, RichOS restores changed contents and the name RichPass.html after renaming or deletion. Stop protecting before editing, moving or deleting it permanently.</p><p>Protection works only while RichOS runs. Other copies are unprotected. Repair cannot retract code already loaded in an open browser tab.</p><p>Source code is readable inside the HTML. Verified bytes identify an approved release; they do not prove it is free of bugs.</p></aside></div></section>", "c": "NOT-RENDERED", "why": "The dialog markup is parsed into headings, guidance and controls, never displayed as raw HTML. RichPass tests exercise opening, closing, focus and the same-view recovery controls."},
  {"s": "Automatic repairs paused", "c": "ACTIONABLE", "why": "Explicit Check now allows one bounded attempt after the persisted pause. Stop protecting remains beside it. richpass.js exercises both paths.", "control": "[data-richpass=\"check\"]", "fixture": null},
  {"s": "Could not open folder permissions.", "c": "ACTIONABLE", "why": "A failed native pane launch is shown beside Folder permissions, which the user can try again. Opening the pane alone never asserts that permission was granted.", "control": "[data-richpass=\"permissions\"]", "fixture": null},
  {"s": "Could not show the RichPass folder.", "c": "ACTIONABLE", "why": "This refusal follows the Show in Folder action and leaves that same action available; the protected path is still displayed. Actual Finder launch is a native release gate.", "control": "[data-richpass=\"show\"]", "fixture": null},
  {"s": "File restored; review notice", "c": "ACTIONABLE", "why": "The Settings row itself opens the persistent repair notice, with Dismiss and Show in Folder. The renderer suite checks acknowledgement and the already-loaded-page limitation.", "control": "#set-richpass-open", "fixture": null},
  {"s": "Folder event monitoring is unavailable. RichOS is checking every 30 seconds while running. Choose Check now to retry.", "c": "ACTIONABLE", "why": "The same panel offers Check now to retry parent-event registration while the bounded periodic fallback continues.", "control": "[data-richpass=\"check\"]", "fixture": null},
  {"s": "Folder permissions are managed by your operating system.", "c": "UNREACHABLE", "why": "The command refuses on non-macOS platforms, whose compiled folderPermissions capability is false. No Folder permissions control is offered there."},
  {"s": "No protected RichPass location.", "c": "INFORMATIONAL", "why": "A defensive Show in Folder refusal when enrollment disappeared. It reports the failed operation rather than requesting an unimplemented action."},
  {"s": "No protected file", "c": "INFORMATIONAL", "why": "Opt-in idle state. The user may deliberately keep using an independent copy; protection is not a required setup step."},
  {"s": "Protect this location", "c": "CONTROL", "why": "The native confirmation button names the exact location reservation; Cancel leaves enrollment unchanged."},
  {"s": "Protection needs attention", "c": "ACTIONABLE", "why": "The problem message is accompanied by Check now for an enrolled location and independent Save for recovery. Permission failures also offer Folder permissions on macOS.", "control": "[data-richpass=\"check\"], [data-richpass=\"save\"]", "fixture": null},
  {"s": "Reserve this exact location for RichPass? {} While RichOS runs, it will automatically replace changed contents and restore RichPass.html after renaming or deletion. Stop protection before editing, moving or deleting it permanently. Other copies are unprotected. An already open browser page cannot be repaired.", "c": "ACTIONABLE", "why": "This is the native consent dialog, with its two real buttons declared by the same MessageDialogBuilder call. It is outside the webview; live signed-app consent acceptance remains a release gate.", "control": "the native Protect this location and Cancel buttons", "fixture": null},
  {"s": "Restoring verified copy", "c": "INFORMATIONAL", "why": "A serialized verified-source replacement is underway. It is progress rather than a request to perform another action."},
  {"s": "RichOS needs folder access. Allow RichOS in System Settings > Privacy & Security > Files & Folders, then repeat the Save or Protect action.", "c": "ACTIONABLE", "why": "The panel offers Folder permissions and explicit Save/Protect actions. Failed enrollment asks to repeat that action, rather than pointing to a Check now button that would have no enrolled path.", "control": "[data-richpass=\"permissions\"], [data-richpass=\"save\"]", "fixture": null},
  {"s": "RichOS restored RichPass.html. Close open RichPass tabs and reopen the verified file. See Settings > RichPass.", "c": "ACTIONABLE", "why": "The in-app notification names Settings > RichPass; the always-available Settings control opens that route. Closing an already-loaded tab is a manual action in the browser by design, not an automatic browser-control promise. The persistent notice offers Show in Folder for the verified copy.", "control": "#set-btn", "fixture": null},
  {"s": "RichPass monitoring could not start. File protection is off. Save a verified copy for standalone use.", "c": "ACTIONABLE", "why": "A failed monitor start does not crash RichOS or claim active protection. Independent Save remains enabled for standalone use.", "control": "[data-richpass=\"save\"]", "fixture": null},
  {"s": "RichPass monitoring is unavailable. Save a verified copy for standalone use.", "c": "ACTIONABLE", "why": "A refused protection operation leaves independent Save available, without an unavailable restart control or a claim of protection.", "control": "[data-richpass=\"save\"]", "fixture": null},
  {"s": "Show in Folder is unavailable on this platform.", "c": "UNREACHABLE", "why": "The initial watcher and its enrolled-location Show control target macOS. Other platforms have no enrollment and no Show action; this is a defensive command guard."},
  {"s": "Verified repair copy unavailable", "c": "ACTIONABLE", "why": "Save and protect explicitly installs the current authenticated bundle instead of silently promoting a missing older repair source. Old-release cache failure is exercised in the core owner tests.", "control": "[data-richpass=\"save-protect\"]", "fixture": null},
  {"s": "Waiting for folder", "c": "ACTIONABLE", "why": "The path stays displayed while unavailable. The user may reconnect the location or explicitly choose a new location with Save and protect; no recursive file chasing occurs.", "control": "[data-richpass=\"save-protect\"]", "fixture": null},
  // THE NAVIGATION RAIL (design round 58, CEO 2026-11-06): its own words, the RichCleaner
  // window's off state it made one click away, and the RichDoctor line under Bust a bug.
  {"s": ", open Settings", "c": "FRAGMENT", "why": "The tail of the initials circle's accessible name, \"<his name>, open Settings\" (nav-rail.js setIdentity). It names what a press on the circle does; the circle is the control."},
  {"s": "RichScribe · needs a permission", "c": "ACTIONABLE", "control": "#nr-scribe", "why": "The rail item's tooltip while RichScribe is on and waits on a Mac permission (its gold dot). The item itself opens the RichScribe sheet, whose Open System Settings fixes it."},
  {"s": "RichScribe, needs a Mac permission", "c": "ACTIONABLE", "control": "#nr-scribe", "why": "The same item's accessible name in that state, so the dot is said and not only shown. The item opens the RichScribe sheet with the permission's own control."},
  {"s": "If RichOS ever won't open, RichDoctor in your menu bar files the same report.", "c": "INFORMATIONAL", "why": "The RichDoctor line at the foot of the Bust a bug panel (Urban's rail recommendation): it tells a user where reporting lives when RichOS cannot open. Nothing to do now; the panel above it is the report."},
  // SwearMeter scope, historical qualifiers and actual recovery affordances.
  {"s": "No verified matches", "c": "INFORMATIONAL", "why": "An empty month in a partial subtotal does not establish a verified zero."},
  {"s": "Saved provider history is over an hour old.", "c": "INFORMATIONAL", "why": "Settings and the SwearMeter card qualify an overdue saved aggregate while the background scan catches up."},
  {"s": "in the last 30 days", "c": "INFORMATIONAL", "why": "Home labels the period covered by its displayed SwearMeter count."},
  {"s": "in the last 30 days · saved history", "c": "INFORMATIONAL", "why": "Home keeps the saved 30-day count visible when the provider aggregate is overdue."},
  {"s": "Partial history: some provider records could not be verified.", "c": "INFORMATIONAL", "why": "The subtotal is qualified when provider records are unavailable or cannot be attributed."},
  {"s": "SwearMeter is preparing your history", "c": "INFORMATIONAL", "why": "The app is performing the initial historical read automatically."},
  {"s": "possible duplicate matches withheld.", "c": "FRAGMENT", "why": "Completes the numerical disclosure about ambiguous provider copies."},
  {"s": "undated matches are included in All history only.", "c": "FRAGMENT", "why": "Completes the numerical disclosure for matches with no recoverable submission date."},
  {"s": "· Last 30 days:", "c": "FRAGMENT", "why": "Separates the all-history subtotal from the rolling numeric result."},
  {"s": "page took over {v} ms", "c": "NOT-RENDERED", "why": "A fragment of the launch timing line (launch_timing.rs), written to the app's log once per launch for the nightly launch-speed gate. It never reaches the window."},
  {"s": "page took over: not reported (the ceiling ended the wait)", "c": "NOT-RENDERED", "why": "A fragment of the launch timing line (launch_timing.rs), written to the app's log when the page never reported its splash. It never reaches the window."},
  {"s": "Card history reader stopped unexpectedly", "c": "NOT-RENDERED", "why": "Startup reader failure is printed to the boot log. The display receives the numeric unavailable state, not this internal error sentence."},
  {"s": "Counts matching words locally in your submitted text, voice transcripts and typed card answers, including quoted text. Counting continues while hidden.", "c": "INFORMATIONAL", "why": "Explains the local counting scope and always-on behavior beside the display-only switch. It requests no action."},
  {"s": "Partial history: some message text could not be attributed (", "c": "FRAGMENT", "why": "The maintained subtotal qualifier is completed by the number of unknown inputs. Missing historical authorship cannot be repaired by a display switch."},
  {"s": "Partial history: some older card answers could not be attributed (", "c": "FRAGMENT", "why": "The historical provenance qualifier is completed by the number of records. It reports unknown older origin rather than asking the user to change it."},
  {"s": "Partial history: some recorded inputs could not be read or recovered.", "c": "INFORMATIONAL", "why": "Qualifies the attributable subtotal when recorded history is incomplete. It does not claim that a preference change can reconstruct missing submissions."},
  {"s": "Saved card inputs are still unavailable", "c": "FRAGMENT", "fixture": "swearmeter-retry-refused", "why": "The native recovery refusal completes the actionable retry failure toast. The same settings view retains Retry SwearMeter."},
  {"s": "SwearMeter display preference was not saved:", "c": "ACTIONABLE", "control": "#set-swearmeter", "fixture": "swearmeter-preference-refused", "why": "A failed display write restores the saved setting and leaves the same enabled switch available for another attempt. Counting continues independently."},
  {"s": "SwearMeter is still unavailable:", "c": "ACTIONABLE", "control": "#set-swearmeter-retry", "fixture": "swearmeter-retry-refused", "why": "An explicit recovery failure preserves the unavailable state and retains the enabled Retry SwearMeter button in settings."},
  {"s": "The recorded result could not be read. Retry in settings.", "c": "ACTIONABLE", "control": "#set-btn", "fixture": "swearmeter-card-unavailable", "why": "The unavailable result on the rail's SwearMeter card points to the always-visible Settings control. Its settings view contains Retry SwearMeter, verified by the dedicated SwearMeter suite."},
  {"s":"<div class=\"sb-head\"><span class=\"sb-name\"><span class=\"richscribe-glyph\" aria-hidden=\"true\"></span>RichScribe</span><span class=\"sb-on","c":"FRAGMENT","why":"The dropdown heading shows the RichScribe glyph and name. The renderer completes this fragment with the current On, Off or Paused status."},
  {"s":"button, input, select, [role='switch']","c":"FRAGMENT","why":"RichVision uses this CSS selector to keep the cue clear of nearby controls. It is never drawn as text."},
  // Optional writing assistance: real actions and recovery controls are exercised by the overlay/settings owners.
  {"s":"</p><p class=\"rp-copy\">Your original text hasn't changed.</p>","c":"FRAGMENT","why":"Closing markup joins the failure explanation to the original-preservation sentence. The full error view is exercised in dictation-overlay.js."},
  {"s":"<button class=\"sb-item is-unavail\" type=\"button\" role=\"menuitem\" aria-disabled=\"true\" data-act=\"rewrite\"><span class=\"sb-check\"></span>Rewrite selected text<span class=\"sb-aside\">Turn RichScribe on</span></button>","c":"CONTROL","why":"Disabled Rewrite menu control names the selection requirement. The writing overlay owner covers the enabled action and refusal views."},
  {"s":"<button class=\"sb-item is-unavail\" type=\"button\" role=\"menuitem\" aria-disabled=\"true\"><span class=\"sb-check\"></span>Clean up last dictation<span class=\"sb-aside\">Nothing to clean up</span></button>","c":"CONTROL","why":"Disabled cleanup menu control explains the absence of a recent draft. It is a control label rather than a request."},
  {"s":"<button type=\"button\" class=\"dov-btn","c":"FRAGMENT","why":"Opening markup for the shared writing action button; the composed control receives its actual label and operation identity."},
  {"s":"<div class=\"mo-body\" id=\"dict-more-body\"><div class=\"mo-row\"><span class=\"mo-row-main\"><span class=\"mo-row-t\">Live preview</span><span class=\"mo-row-s\"></span></span><button class=\"dict-switch\" type=\"button\" role=\"switch\" data-act=\"voc-preview\" aria-label=\"Live preview\" aria-checked=\"\" aria-disabled=\"\" ></button></div><div class=\"mo-row\"><span class=\"mo-row-main\"><span class=\"mo-row-t\">Allow writing assistance with Claude</span><span class=\"mo-row-s\">When you choose Clean up or Rewrite, your text and instruction are sent to Claude using your current account. Your voice stays on this Mac. This uses your Claude subscription limits. Permission is requested the first time you choose either action.</span></span><button class=\"dict-switch\" type=\"button\" role=\"switch\" data-act=\"writing-allowed\" aria-label=\"Allow writing assistance with Claude\" aria-checked=\"\" ></button></div><div class=\"mo-row\"><span class=\"mo-row-main\"><span class=\"mo-row-t\">Clean up automatically</span><span class=\"mo-row-s\">RichScribe can send draft text while you speak and matching spelling hints to Claude Code using your current subscription. If Claude Code is unavailable and Codex reviews are enabled in RichOS, Codex can clean up the same text using your ChatGPT subscription. Longer recordings can use several requests. On Apple silicon, RichScribe downloads S1-mini by Superwhisper (484 MB) to format text on this Mac. RichScribe also checks spellings locally against your available RichFinder folders, Loro memory and saved vocabulary across companies. Your audio and file paths stay on this Mac.</span></span><button class=\"dict-switch\" type=\"button\" role=\"switch\" data-act=\"automatic-cleanup\" aria-label=\"Clean up automatically\" aria-checked=\"\" ></button></div><p class=\"mo-note\"><span>Your recent draft stays in memory for up to 30 minutes while RichOS is open. It isn't saved after you quit.</span></p></div>","c":"CONTROL","why":"More options contains the preview, writing assistance and automatic cleanup switches. Each explanation appears beside its own switch."},
  {"s":"<p class=\"rp-copy\" role=\"status\">Your original text stays unchanged while I prepare a revision.</p>","c":"INFORMATIONAL","why":"The pending proposal preserves the original and offers Cancel. This sentence reports ongoing work rather than requesting an action."},
  {"s":"<p class=\"rp-copy\">Your original stays in","c":"FRAGMENT","why":"The sentence is completed by the escaped destination name and the explicit Replace condition. The proposal owner verifies both Replace and safe Copy controls."},
  {"s":"Your text and editing instruction are sent to Claude using your current account. Your voice stays on this Mac. This uses your Claude subscription limits.","c":"INFORMATIONAL","why":"The writing-assistance privacy notice (writing-notice.js), shown by the menu bar menu and by Settings' Allow writing assistance with Claude switch, always beside Continue, Not now and the fixed privacy policy control. dictation-overlay.js and dictation.js prove showing it submits nothing."},
  {"s":"<p class=\"rp-status is-bad\" role=\"alert\">Couldn't copy. Try again.</p>","c":"ACTIONABLE","why":"A failed clipboard copy retains the revision and offers Copy again beside Cancel. The proposal owner renders and exercises this same view.","control":"[data-act=\"writing-copy\"]","fixture":null},
  {"s":"<p class=\"rp-warn\" role=\"status\">I can't safely replace that text here. Copy the revision instead.</p>","c":"ACTIONABLE","why":"An unsafe target offers Copy in place of Replace before any write. The proposal owner asserts this warning and exercises the actual Copy action.","control":"[data-act=\"writing-copy\"]","fixture":null},
  {"s":"<section class=\"overlay-panel dict-panel\"> <header class=\"dict-heading\"><div><p class=\"dict-eyebrow\">Settings</p><h2 id=\"dict-title\" class=\"app-title app-title--sheet\"><img class=\"app-title-icon\" src=\"assets/app-icons/richscribe-128.png\" alt=\"\" /><span class=\"app-title-name\">RichScribe</span></h2> <p class=\"dict-lede\">Type with your voice in any app on your Mac. Your words appear where your cursor is.</p></div> <button id=\"dict-close\" type=\"button\" aria-label=\"Close RichScribe\"></button></header> <div class=\"dict-body\"><div id=\"dict-col\" class=\"dict-col\"></div> <div class=\"dict-how\"> <h3 class=\"dict-how-title\">Try it here</h3> <div id=\"dict-try\" class=\"dict-try\" contenteditable=\"true\" spellcheck=\"false\" role=\"textbox\" aria-multiline=\"true\" aria-label=\"Try RichScribe here\" data-ph=\"\"></div> <p id=\"dict-try-note\" class=\"dict-how-p is-soft\" hidden></p> <div class=\"dict-how-sec\"> <p class=\"dict-how-h\">While you talk</p> <p class=\"dict-how-p is-soft\">A small bar at the bottom of your screen shows I'm listening. It never takes your cursor away.</p> <div class=\"dict-samples\" aria-hidden=\"true\"> <div class=\"dict-bar is-listen\" id=\"dict-sample-listen\"><span class=\"dict-orb\"></span><span class=\"dict-meter\"><i></i><i></i><i></i><i></i><i></i><i></i><i></i></span><span class=\"dict-label\">Listening</span><span class=\"dict-time\">0:03</span></div> <div class=\"dict-bar is-write\"><span class=\"dict-orb\"></span><span class=\"dict-label\">Writing it down&hellip;</span></div> <div class=\"dict-bar is-done\"><span class=\"dict-orb\"></span><span class=\"dict-label\">Added</span></div> </div> </div> <div class=\"dict-how-sec\"> <p class=\"dict-how-h\">Not the same as talking to me</p> <p class=\"dict-how-p is-soft\">The round button beside my message box sends what you say to me. RichScribe only types. You read it, fix it if you like and send it yourself.</p> </div> <div class=\"dict-how-sec dict-priv\"><p class=\"dict-how-p\"><b>Your voice is transcribed on this Mac.</b> Requested writing assistance sends your text and transcribed editing instruction to Claude only after you allow it.</p></div> </div></div></section>","c":"FRAGMENT","why":"Settings markup surrounds the voice-local and consented-writing privacy explanation. The settings owner checks the complete rendered text and controls."},
  {"s":"Anthropic's privacy policy","c":"CONTROL","why":"The explicit consent panel opens the fixed provider policy through this button. It is a control label, not an error status."},
  {"s":"Check the destination app. If needed, use ⌘Z to undo.","c":"ACTIONABLE","why":"An ambiguous native paste closes with Check rather than claiming success. Close returns to the unchanged destination focus; native Command-Z belongs to that app, never an automatic second edit.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"Claude isn't available on this account.","c":"ACTIONABLE","why":"The unavailable-account error offers the existing Claude accounts view, explicit Try again and Cancel. No new account workflow is introduced.","control":"[data-act=\"writing-accounts\"]","fixture":null},
  {"s":"Clean up last dictation","c":"CONTROL","why":"The existing menu action requests an optional cleanup of the last retained dictation. Ordinary recording and delivery never invoke it automatically."},
  {"s":"I couldn't capture your editing instruction. Try again.","c":"ACTIONABLE","why":"A failed local instruction retains the selected original and offers explicit Try again or Cancel. The overlay owner checks the enabled controls for this error.","control":"[data-act=\"writing-retry\"]","fixture":null},
  {"s":"I couldn't prepare a revision.","c":"ACTIONABLE","why":"A failed proposal retains the original and offers explicit Try again or Cancel. The writing host never retries automatically.","control":"[data-act=\"writing-retry\"]","fixture":null},
  {"s":"No recent draft to clean up.","c":"ACTIONABLE","why":"No retained dictation can be cleaned. Cancel returns to ordinary recording without sending text or silently choosing a different subject.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"Preparing writing assistance…","c":"INFORMATIONAL","why":"Preparation is bounded and cancellable. It requests no separate user action and does not claim the provider is already ready."},
  {"s":"Replaced. Use ⌘Z to undo.","c":"ACTIONABLE","why":"The completed edit explains the destination app native Undo shortcut. Close returns the user to that app; the native fixture verifies one Undo restores the original.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"Rewrite selected text","c":"CONTROL","why":"The existing menu action captures an exact selection and a separately recorded editing instruction. The action never treats ordinary dictation as a command."},
  {"s":"Select the text you want to change, then try again.","c":"ACTIONABLE","why":"Empty-selection refusal offers Cancel so the user can select text in the destination and choose Rewrite again. No whole-document or guessed-text fallback exists.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"Tell me how to change it","c":"INFORMATIONAL","why":"The instruction recording bar distinguishes editing speech from ordinary dictation. Existing Finish and Cancel controls are tested in the overlay owner."},
  {"s":"That text is too long for writing assistance. Select a shorter passage.","c":"ACTIONABLE","why":"Oversized input is rejected without truncation. Cancel returns to the destination so the user can select a shorter passage before choosing Rewrite again.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"The original field is unavailable","c":"NOT-RENDERED","why":"An internal Anchor replacement Result message. The writing caller converts an unavailable field into the finite Copy fallback rather than rendering this error string."},
  {"s":"This writing request has expired.","c":"ACTIONABLE","why":"Expired work cannot apply text. Close is available and clears the completed panel; a new explicit action is required for new work.","control":"[data-act=\"writing-cancel\"]","fixture":null},
  {"s":"Writing assistance needs an internet connection.","c":"ACTIONABLE","why":"Offline writing preserves the original and offers explicit Try again or Cancel. Local dictation remains independent of this optional network operation.","control":"[data-act=\"writing-retry\"]","fixture":null},
  {"s":"Your Claude limit has been reached.","c":"ACTIONABLE","why":"Quota refusal offers existing Claude accounts guidance, explicit Try again and Cancel. The writing request does not switch accounts or retry automatically.","control":"[data-act=\"writing-accounts\"]","fixture":null},
  {"s":"Your change wasn't saved. Try again.","c":"ACTIONABLE","why":"The existing More options permission switch remains beside the save error. In-memory revocation still applies and the save can be attempted explicitly again.","control":"[data-act=\"writing-allowed\"]","fixture":null},
  {"s":"Your original text hasn't changed.","c":"INFORMATIONAL","why":"Cancellation and non-editing outcomes truthfully preserve the original. The panel supplies Close without asking for another edit."},
  // RichConnect's per-connection setup limit (phone/connect/client.rs setup_limit): the composed refusal
  // says how many new Macs a day one connection may set up and how long until this one can be.
  {"s":"This Mac can be set up","c":"FRAGMENT","why":"The head of the setup-limit refusal's last sentence in phone/notifications.rs, replaced there by the reply-notification wording; the full sentence is composed in connect/client.rs with the wait the service gives (2026-12-12). Nothing on this Mac can shorten the wait, so the sentence is the whole answer."},
  {"s":"Reply notifications can be turned on","c":"FRAGMENT","why":"The same refusal's last sentence when a push-only setup is refused (phone/notifications.rs), completed by the wait the service gives; the phone shows it as the Mac said it."},
  {"s":"until you choose Replace.</p>","c":"FRAGMENT","why":"The final clause completes the destination-specific original-preservation sentence. Replace remains an explicit proposal control."},
  // RichScribe vocabulary, provisional preview and bounded recovery.
  {"s":"</p><p class=\"rp-life\">This draft stays in memory until","c":"FRAGMENT","why":"A composed RichScribe markup fragment completed by dynamic text or adjoining renderer output. The settings and overlay suites render the complete views, including their actual inputs and recovery controls."},
  {"s":"<div class=\"mo-row\"><span class=\"mo-row-main\"><span class=\"mo-row-t\">Learn spelling corrections</span><span class=\"mo-row-s\">When you dictate again in the same supported field, RichScribe can check a short stretch of text around the last insertion. It saves up to 64 name changes on this Mac across companies and records whether the text changed. After two matching corrections it can reuse a spelling. Turning this or automatic cleanup off erases saved changes.</span></span><button class=\"dict-switch\" type=\"button\" role=\"switch\" data-act=\"learn-spelling\" aria-label=\"Learn spelling corrections\" aria-checked=\"\" ></button></div><p class=\"mo-note\"><span>To recover the original wording after cleanup, press Option + before you dictate again. If the text has changed, you can copy the original instead.</span></p>","c":"CONTROL","why":"The learning switch explains what is saved. Each saved spelling has its own Forget button. The note gives the recovery shortcut."},
  {"s":"<p class=\"rp-life\">To restore this text, return to the unchanged insertion and press Option +","c":"ACTIONABLE","control":"[data-act=\"recovery-copy\"]","fixture":null,"why":"The original text panel fills in the configured key and offers Copy beside the original whenever this instruction appears."},
  {"s":"Original before edits","c":"CONTROL","why":"Accessible name and heading of the panel opened from the original text menu item."},
  {"s":"Original before edits…","c":"CONTROL","why":"Menu command that opens the original text panel."},
  {"s":"Paused because spellings conflict","c":"ACTIONABLE","control":"[data-act=\"forget-spelling\"]","fixture":null,"why":"Each conflicting spelling has a Forget button on its row. Removing the conflicting entry allows the other spelling to be used."},
  {"s":"Personal spelling rules","c":"INFORMATIONAL","why":"Accessible name of the table of personal spelling rules when no company is selected."},
  {"s":"Spelling rules for","c":"FRAGMENT","why":"The company name completes the accessible label of the spelling rules table."},
  {"s":"Waiting for a second correction","c":"INFORMATIONAL","why":"Describes a tentative spelling. RichScribe waits for another matching edit before using it. The row also offers Forget."},
  {"s":"Enable automatic cleanup first.","c":"NOT-RENDERED","why":"The settings command rejects enabling learning while automatic cleanup is off. The settings handler shows its own save failure message."},
  {"s":"The saved spellings changed. Reopen settings.","c":"NOT-RENDERED","why":"The settings command rejects a stale Forget request. The settings handler catches the error and shows its own save failure message."},
  {"s":"You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure and context settings; clean the transcript to match those settings and output only the cleaned text.","c":"NOT-RENDERED","why":"Instruction sent to the local speech text formatter. It is never displayed."},
  // Private launch diagnostics collected by Bust a bug.
  { s: "waiting for startup", c: "NOT-RENDERED", why: "The launch snapshot records that Send preceded the startup decision." },
  { s: "waiting for company", c: "NOT-RENDERED", why: "The snapshot records a pending company choice. The picker itself holds the controls." },
  { s: "returned to composer", c: "NOT-RENDERED", why: "The snapshot records withdrawal. The composer displays the cancellation line separately." },
  // The document search test module builds a temporary index and checks its results.
  {"s":"Apple's sentence embedding for 'en' is not available on this Mac.","c":"NOT-RENDERED","why":"Error returned by the stand-in embedding loader in document search tests."},
  {"s":"Malachite replacement note.","c":"NOT-RENDERED","why":"Replacement document in a temporary search test folder."},
  {"s":"Zirconium local note.","c":"NOT-RENDERED","why":"Temporary document used by the search test fixture."},
  {"s":"fixture cleanup: {error}","c":"NOT-RENDERED","why":"The search test fixture writes a failed directory cleanup to standard error."},
  {"s":"{what}: {path} not on the palette's first page","c":"NOT-RENDERED","why":"Diagnostic from a search test assertion about the first page of results."},
  {"s":"<button class=\"sb-item is-unavail\" type=\"button\" role=\"menuitem\" aria-disabled=\"true\"><span class=\"sb-check\"></span>Recover last draft<span class=\"sb-aside\">","c":"CONTROL","why":"A dynamic control template for the existing optional settings or native recovery surface. Real settings/overlay tests render and operate its controls; dynamic attributes and inserted values complete this source fragment."},
  {"s":"<button class=\"sb-item\" type=\"button\" role=\"menuitem\" aria-haspopup=\"true\" aria-expanded=\"","c":"CONTROL","why":"A dynamic control template for the existing optional settings or native recovery surface. Real settings/overlay tests render and operate its controls; dynamic attributes and inserted values complete this source fragment."},
  {"s":"<div class=\"dh dhm","c":"FRAGMENT","why":"A composed RichScribe markup fragment completed by dynamic text or adjoining renderer output. The settings and overlay suites render the complete views, including their actual inputs and recovery controls."},
  {"s":"<div class=\"voc-form\" role=\"group\" aria-labelledby=\"voc-form-t\"><p class=\"voc-form-t\" id=\"voc-form-t\"></p> <div class=\"voc-fields\"><label class=\"voc-field\"><span class=\"voc-label\">Correct spelling</span><input class=\"voc-input\" id=\"voc-spell\" autocomplete=\"off\" spellcheck=\"false\" value=\"\" aria-describedby=\"voc-help\" ></label> <label class=\"voc-field\"><span class=\"voc-label\">Heard as<span class=\"voc-optional\">Optional</span></span><input class=\"voc-input\" id=\"voc-heard\" autocomplete=\"off\" spellcheck=\"false\" value=\"\" placeholder=\"\" aria-describedby=\"voc-help\" ></label></div> <p class=\"voc-help\" id=\"voc-help\">This fixes the spelling when RichScribe hears these words. It does not teach pronunciation. You can add another mishearing later.</p> <div class=\"voc-preview\" id=\"voc-preview\"></div> <div class=\"voc-form-acts\"><button class=\"dict-btn\" type=\"button\" data-act=\"voc-cancel\" >Cancel</button><button class=\"dict-btn voc-save\" id=\"voc-save\" type=\"button\" data-act=\"voc-save\" ></button></div></div>","c":"CONTROL","why":"A dynamic control template for the existing optional settings or native recovery surface. Real settings/overlay tests render and operate its controls; dynamic attributes and inserted values complete this source fragment."},
  {"s":"<div class=\"voc-table\" role=\"table\" aria-label=\"\"><div class=\"voc-tr voc-th\" role=\"row\"><span role=\"columnheader\">Correct spelling</span><span role=\"columnheader\">Heard as</span><span role=\"columnheader\" aria-label=\"Actions\"></span></div>","c":"FRAGMENT","why":"The renderer supplies the personal or company vocabulary label and adds the rows and their editing controls."},
  {"s":"<p class=\"rp-status is-bad\" role=\"alert\">Couldn't copy. Your draft is still here.</p>","c":"ACTIONABLE","control":"[data-act=\"recovery-copy\"]","fixture":null,"why":"Recovery copy failure keeps the full draft visible with Copy available again and Close beside it. The key menu panel remains usable."},
  {"s":"<p class=\"sb-mid\" role=\"status\">Changes apply to your next recording.</p>","c":"INFORMATIONAL","why":"The recording menu explains when a new explicit company selection applies. The recording continues using its frozen company rules."},
  {"s":"<p class=\"voc-preview-t\">Enter the correct spelling to see what changes.</p>","c":"ACTIONABLE","control":"#voc-spell","fixture":null,"why":"The empty approval preview asks for spelling in the input immediately above it. Saving an empty spelling leaves this editor intact."},
  {"s":"<p class=\"voc-preview-t\">Replaces ‘’ with ‘’. Matches whole words, including at the start of a sentence.</p> <p class=\"voc-ex\"><span class=\"voc-ex-from\">“ is ready.”</span><span class=\"voc-ex-to\">“<mark></mark> is ready.”</span></p>","c":"FRAGMENT","why":"A composed RichScribe markup fragment completed by dynamic text or adjoining renderer output. The settings and overlay suites render the complete views, including their actual inputs and recovery controls."},
  {"s":"<p class=\"voc-state\">No spelling rules yet.</p>","c":"ACTIONABLE","control":"[data-act=\"voc-add\"], #voc-spell","fixture":null,"why":"An empty vocabulary offers Add spelling. While that editor is open its spelling field occupies the same section."},
  {"s":"<section class=\"dict-sec\" id=\"dict-vocabulary\"><div class=\"dict-sec-h\"><h4 class=\"dict-sec-t\">Vocabulary</h4></div><p class=\"voc-lede\">Personal spellings work anywhere you dictate. Use them for names or terms RichScribe consistently mishears.</p>","c":"ACTIONABLE","control":"[data-act=\"voc-add\"], [data-act=\"voc-cancel\"]","fixture":null,"why":"The user can add a personal spelling with or without a registered company. The active editor supplies Cancel."},
  {"s":"<section class=\"dict-sec\"><button class=\"mo-toggle\" type=\"button\" data-act=\"voc-more\" aria-expanded=\"\" aria-controls=\"dict-more-body\">More options<span class=\"mo-sum\">Live preview </span></button>","c":"CONTROL","why":"A dynamic control template for the existing optional settings or native recovery surface. Real settings/overlay tests render and operate its controls; dynamic attributes and inserted values complete this source fragment."},
  {"s":"<span class=\"dhx-acts\"><button class=\"dov-btn is-quiet\" type=\"button\" data-bar-act=\"recover\">Recover last draft</button></span>","c":"CONTROL","why":"A dynamic control template for the existing optional settings or native recovery surface. Real settings/overlay tests render and operate its controls; dynamic attributes and inserted values complete this source fragment."},
  {"s":"An earlier draft is in Recover last draft.","c":"INFORMATIONAL","why":"Explains which item occupies the one recovery slot. It does not replace the newer result or ask the user to resolve the old item before recording."},
  {"s":"Change this setting in the other open copy of RichOS that is running RichScribe.","c":"ACTIONABLE","control":"the other open RichOS copy's RichScribe settings, reached through the macOS Dock","fixture":null,"why":"Cross-copy ownership refusal. This webview cannot mutate another company profile. The other running app owns that settings view; native cross-copy operation is outside this page and remains a native acceptance gate."},
  {"s":"Enter the correct spelling.","c":"ACTIONABLE","control":"#voc-spell","fixture":null,"why":"The inline validation is beside its existing input. It preserves the editor and does not install an empty rule. tests/dictation.js drives this editor."},
  {"s":"No recent draft","c":"INFORMATIONAL","why":"Disabled recovery menu row. There is nothing to recover and ordinary dictation remains available."},
  {"s":"Not added. Copied.","c":"ACTIONABLE","control":"the Command-V key named in the result bar","fixture":null,"why":"No paste was dispatched. Its supporting line names Command-V for deliberate manual paste; the native destination is outside this webview. tests/dictation-overlay.js renders the outcome and supporting line."},
  {"s":"Not added. Couldn't copy.","c":"ACTIONABLE","control":"[data-bar-act=\"recover\"]","fixture":null,"why":"The first failed copy retains the draft and offers Recover last draft on this result bar. Later bounded-slot failures explicitly say the earlier draft is retained. tests/dictation-overlay.js verifies both states."},
  {"s":"Recording discarded because the destination is a password field.","c":"INFORMATIONAL","why":"Secure destination safety result. No clipboard or recovery copy exists and this completed operation cannot be recovered."},
  {"s":"Recover last draft","c":"CONTROL","why":"The existing recovery command label or its dialog accessible name. tests/dictation-overlay.js exercises opening, Copy, Close and expiry."},
  {"s":"Recover last draft…","c":"CONTROL","why":"The existing recovery command label or its dialog accessible name. tests/dictation-overlay.js exercises opening, Copy, Close and expiry."},
  {"s":"Restart RichOS to update RichScribe before changing its settings.","c":"ACTIONABLE","control":"the macOS RichOS app menu's Quit RichOS control, then reopening RichOS","fixture":null,"why":"The connected older key owner cannot accept the new settings protocol. Restart is an explicit user action through the existing macOS app menu; no automatic restart or settings write is attempted."},
  {"s":"Restart RichOS to update RichScribe before changing its vocabulary.","c":"ACTIONABLE","control":"the macOS RichOS app menu's Quit RichOS control, then reopening RichOS","fixture":null,"why":"The connected older key owner cannot accept company-scoped publications. The existing native Quit/reopen action is required; no company data is sent to an unidentified owner."},
  {"s":"Quit RichOS and open it again to use Talk to Rich.","c":"ACTIONABLE","control":"the macOS RichOS app menu's Quit RichOS control, then reopening RichOS","fixture":null,"why":"Talk to Rich could not read the conversation state before opening the microphone. Reopening RichOS reloads the conversation state."},
  {"s":"RichScribe can't dictate into a password field.","c":"INFORMATIONAL","why":"A known secure field was rejected before capture. It is a capability limit, not a permission request or a recording waiting for action."},
  {"s":"That company is no longer available. Choose a company again.","c":"ACTIONABLE","control":"#voc-company, [data-act=\"voc-cancel\"]","fixture":null,"why":"A stale company cannot receive a save. The existing Cancel exits a stale editor and the explicit selector chooses an available company; no company is inferred."},
  {"s":"The destination changed.","c":"FRAGMENT","why":"Prefix of the Not added result and its copy/recovery instructions, not a standalone request."},
  {"s":"The selected company changed. Choose the company again before saving this spelling.","c":"ACTIONABLE","control":"[data-act=\"voc-cancel\"]","fixture":null,"why":"The open editor retains input, disables Save and keeps Cancel even when vocabulary becomes None. Cancel returns to the explicit company selector. The real settings suite tests both company switch and None."},
  {"s":"The vocabulary company changed. Choose it again before saving.","c":"NOT-RENDERED","why":"Internal fallible settings-update validation, mapped to the generic previous-rules-still-apply message at the API boundary. The UI has its separate stale-editor sentence."},
  {"s":"These newest words aren't kept anywhere else.","c":"INFORMATIONAL","why":"Honest limit after a later unresolved result could not be copied while the earlier draft holds Recover. It does not imply an additional hidden draft."},
  {"s":"This draft has expired.","c":"INFORMATIONAL","why":"The memory retention deadline has passed. Close is present but there is no action that can restore this expired draft."},
  {"s":"This replaces the previous copied draft. The earlier draft is still in Recover last draft.","c":"INFORMATIONAL","why":"The third unresolved result explicitly reports which clipboard-only item was displaced. The protected earlier recovery item remains available."},
  {"s":"This vocabulary couldn't be read. Your words will be written without spelling changes.","c":"INFORMATIONAL","why":"Optional vocabulary failed to load. Ordinary local dictation keeps working with the recognized words unchanged; no automatic repair or deletion is offered."},
  {"s":"This vocabulary isn't available. Your words will be written without spelling changes.","c":"INFORMATIONAL","why":"The selected vocabulary cannot be used. The fallback is unmodified local transcription, not a blocked recording or a required setup flow."},
  {"s":"Your change wasn't saved. The previous rules still apply.","c":"INFORMATIONAL","why":"The failed save outcome. The same editor retains input and offers Save again and Cancel; the existing approved rules remain active. tests/dictation.js exercises the real failed-save flow."},
  {"s":"Your choice wasn't saved. The previous vocabulary still applies.","c":"INFORMATIONAL","why":"The menu choice failed to persist. The menu retains the existing explicit company and its selector instead of claiming the new choice was applied."},
  {"s":"Your draft is in Recover last draft.","c":"INFORMATIONAL","why":"Explains where the first uncertain or failed delivery was retained. The result bar supplies Recover last draft when needed; tests/dictation-overlay.js verifies that action."},
  {"s":"button, input, textarea, select, [contenteditable], [tabindex='0']","c":"NOT-RENDERED","why":"A querySelectorAll selector for the settings keyboard focus loop. It never becomes user-visible text."},
  {"s":"can't reach me.</span></p>","c":"FRAGMENT","why":"Tail of the blocked-key warning on the recording bar, which retains Finish and Cancel."},
  {"s":"is hiding your keys, so","c":"FRAGMENT","why":"Middle of the blocked-key warning. Finish and Cancel remain in the same recording bar."},
  {"s":"or until you quit RichOS. It isn't saved after you quit.</p>","c":"FRAGMENT","why":"Tail of the recovery retention sentence after its actual expiry time."},
  {"s":"the destination app","c":"FRAGMENT","why":"Fallback app label inside a composed destination/result sentence, never an inferred application identity."},
  {"s":"the words could not be put in place; the recognized draft is held for recovery","c":"NOT-RENDERED","why":"A content-free dictation.log diagnostic. The bar renders the separate honest delivery message and its recovery control."},
  {"s":"to paste your words.","c":"FRAGMENT","why":"The Not added supporting line after the Command-V key cap. It describes deliberate manual paste."},
  {"s":"{FILE_NAME} could not be written: {e}","c":"NOT-RENDERED","why":"The locked settings store IO error. Vocabulary saves map this to the generic retained-rules error; other dictation callers log it. It is not a product instruction."},
  {"s":"· Finished at","c":"FRAGMENT","why":"Recovery metadata between the app name and the completion time."},
  {
    "s": "unsupported web push service; refused: {}",
    "c": "NOT-RENDERED",
    "why": "Internal PhoneError from the outbound Web Push allowlist. The Mac logs this refusal; the phone receives the existing generic API error. It is not rendered as a CEO instruction or a desktop state."
  },
  {
    "s": "the navigation file could not be read, so it was left untouched and this change was not saved",
    "c": "INFORMATIONAL",
    "why": "The io::Error from NavStore::persist (nav.rs) over an unreadable navigation file, returned by rename_thread, set_thread_pinned and set_thread_archived as Err(String). main.js `saveNavChange` renders it, sentence-cased with a full stop, in `#nav-save-note` in the rail where he pinned, archived or renamed; the next successful change clears it. It states the outcome and asks nothing. tests/thread-switch.js checks it and its contrast in both themes."
  },
  {
    "s": "the companies changed while you were reordering them. Try again",
    "c": "ACTIONABLE",
    "control": "#rail-nav .nav-group--entity .nav-group-label",
    "fixture": null,
    "why": "The sidebar shows the save refusal and restores the saved order. Dragging a company row in that sidebar retries the move."
  },
  {"s":":scope > [data-company]","c":"NOT-RENDERED","why":"The DOM selector that finds company rows before reordering New Chat and the company picker."},
  // Native notification API states.
  {"s": "Invalid notification registration", "c": "UNREACHABLE", "why": "Defensive duplicate validation inside the native notification desk. The authenticated route rejects malformed registrations before calling it and the native adapter supplies fixed bundle/environment values."},
  {"s": "Native notifications are unavailable", "c": "UNREACHABLE", "why": "Default bridge refusal. Production overrides it and routes refuse unsupported native-push capability before calling the default."},
  {"s": "Reply notifications could not reach the service. Your conversation still works. Retry notifications in settings.", "c": "ACTIONABLE", "control": "#notifications-refresh", "fixture": null, "why": "Phone notification setup failure. The native settings view contains Retry notifications alongside its status; shared client tests prove that failure does not disable text."},
  {"s": "This phone is no longer paired.", "c": "INFORMATIONAL", "why": "A registration racing revocation is rejected. No notification registration is retained for the revoked device. The route translates it to a bounded failure response."},

  // ---- SCREENSHOTS AND FILES ON THE MAC COMPOSER (CEO §86, 2026-09-24) -------------------
  // `ui/attachments.js`, `src-tauri/src/mac_attachments.rs` and the `Origin::Mac` arm of
  // `src-tauri/src/phone/attachments.rs`. Every refusal renders in `#attach-note` under the
  // composer as "<file name>: <sentence>"; `tests/attachments.js` checks 3 and 5 render them.
  // Drop and paste are gestures, not buttons, so a sentence asking him to add a file again
  // names the composer field (`#input`), which is where both land.
  {"s": "Waiting for the screen to unlock", "c": "INFORMATIONAL", "why": "CEO §56: the line under the turn that gave a job waiting for the Mac's screen (timeline.js durationRow). The wait resolves by itself at the unlock and nothing asks him to unlock, so there is no control that could exist for it. tests/screen-wait.js."},
  {"s": "I'll carry on the moment it's back.", "c": "INFORMATIONAL", "why": "CEO §56: the accessible name's second half on the screen-wait line. A promise the app keeps by itself; it asks nothing."},
  {"s": "The screen is back, so this is carrying on", "c": "INFORMATIONAL", "why": "CEO §56: the same line once the screen is back, until Stu reports on the job. States what is happening; asks nothing."},
  {"s": "The screen is back, so this is carrying on.", "c": "INFORMATIONAL", "why": "The record's carrying-on detail (screen::says::carrying_on) that timeline.js reads to show the line above. Not drawn itself; the same fact, asking nothing."},
  {"s": "1 file attached", "c": "INFORMATIONAL", "why": "The accessible name of the tray's list (`#attach-list`), counting what is on the composer. It asks nothing."},
  {"s": ", not copied; read them where they are):", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": ", saved by RichOS):", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": ", saved on this Mac):", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": "Attached from the phone (", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": "Folders on this Mac (", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": "recordings, read where they are):", "c": "NOT-RENDERED", "why": "Part of the saved block grammar used to recognize attachments in a user message."},
  {"s": "1 file you attached", "c": "FRAGMENT", "why": "Accessible label of the attachment list on a user message."},
  {"s": "files you attached", "c": "FRAGMENT", "why": "Accessible label of the attachment list on a user message."},
  {"s": "This file can’t be opened safely.", "c": "INFORMATIONAL", "why": "The attachment card reports that the file could not be opened or is no longer available."},
  {"s": "Couldn’t open this file.", "c": "INFORMATIONAL", "why": "The attachment card reports that the file could not be opened or is no longer available."},
  {"s": "No longer on this Mac", "c": "INFORMATIONAL", "why": "The attachment card reports that the file could not be opened or is no longer available."},
  {"s": "Show in Finder:", "c": "FRAGMENT", "why": "The folder name completes the spoken label of its Finder button."},
  {"s": "The file picker did not open. Nothing was attached; try the plus again or drop the files on the window.", "c": "ACTIONABLE", "control": "#attach-add", "fixture": null, "why": "Round 50/51's plus: `attach_pick_files` in `mac_attachments.rs` when the macOS file picker could not be shown or did not answer. `attachments.js` `addPicked` shows it on the tray's line (#attach-note); the plus that asked is in the same row, and a drop works too."},
  {"s": "Drop files or folders here to hand them to Rich", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "Round 51's drop-zone words (`r51.js` `dragOn`), shown only while a drag carrying files or folders is over the window (`rich://file-drag`). The action is the drop he is already making; the composer it lands on is on screen. tests/attachments.js check 8 shows and hides it."},
  {"s": "A file is still being added. Press Send again in a moment.", "c": "ACTIONABLE", "control": "#send", "fixture": null, "why": "Send pressed while a pasted or dropped file is still crossing to the desk. Send stays enabled beside it."},
  {"s": "A message can carry at most 10 files.", "c": "INFORMATIONAL", "why": "The desk's count ceiling, prefixed with the name of the file that crossed it. Nothing was attached; the ten already on the composer stay. tests/attachments.js check 3."},
  {"s": "// RichOS retired its phone web page. This removes it from this browser. self.addEventListener('install', () => self.skipWaiting()); self.addEventListener('activate', (event) => event.waitUntil((async () => { for (const key of await caches.keys()) await caches.delete(key); await self.registration.unregister(); for (const client of await self.clients.matchAll({ type: 'window' })) client.navigate(client.url); })()));", "c": "NOT-RENDERED", "why": "`phone/routes.rs` RETIRE_WORKER: the service worker served at /sw.js to a phone browser that once installed the retired phone web page (CEO, 2026-10-30); a script for that browser, never drawn in this window."},
  {"s": "<!doctype html> <html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><meta name=\"color-scheme\" content=\"light dark\"><title>Use the RichConnect app</title><style>body{font:18px/1.5 -apple-system,system-ui,sans-serif;margin:0;padding:48px 24px;background:#ffffff;color:#1a1a1a}main{max-width:32em;margin:0 auto}h1{font-size:24px}@media (prefers-color-scheme:dark){body{background:#141414;color:#f2f2f2}}</style></head><body><main><h1>Use the RichConnect app</h1><p>RichOS no longer has a phone web page. To talk to Rich from your phone, use the RichConnect app: open it and scan the code your Mac shows.</p></main></body></html>", "c": "NOT-RENDERED", "why": "`phone/routes.rs` RETIRED_PAGE: the plain page a phone's browser gets at the retired phone web page's address (CEO, 2026-10-30); drawn by that browser, never in this window."},
  {"s": "RichOS can't take this kind of file yet. Photos, PDFs, text and Office documents work. Nothing was attached.", "c": "INFORMATIONAL", "why": "The Mac's unknown-type refusal (`Origin::Mac`), prefixed with the file's name. It names what does work and asks nothing."},
  { s: "This screenshot is no longer waiting to be attached.", c: "INFORMATIONAL", why: "The composer reports an expired or already consumed RichGlance request. The companion keeps its chooser available when the handoff fails." },
  { s: "The selected chat could not receive this screenshot.", c: "INFORMATIONAL", why: "The composer refused a stale or mismatched RichGlance destination. The companion keeps the controls for choosing a destination." },
  {"s": "RichOS couldn't add this file. Nothing was attached.", "c": "INFORMATIONAL", "why": "The tray's fallback when a refusal arrives with no sentence of its own. States the outcome only."},
  {"s": "RichOS couldn't attach your files just now. They are still attached; press Send to try again.", "c": "ACTIONABLE", "control": "#send", "fixture": null, "why": "`commit_attachments` failed without a sentence. His words and files stay on the composer, and Send is the control that retries."},
  {"s": "RichOS couldn't read this file. Nothing was attached.", "c": "INFORMATIONAL", "why": "A dropped path that could not be opened (moved or deleted between drag and drop, or unreadable). States the outcome only."},
  {"s": "RichOS couldn't save this file just now. Nothing was attached; try again.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "The desk could not write the staged file. Trying again is a paste or drop onto the composer field, which is on screen."},
  {"s": "RichOS is holding too many unsent files. Send or remove some, then try again.", "c": "ACTIONABLE", "control": "#send", "fixture": null, "why": "The desk's 200 MiB unsent budget for this Mac. Send, and each chip's own Remove control, are both in the same view."},
  {"s": "That drop is no longer available. Drop the file again.", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "A drop number the Rust shelf no longer holds (read once, or more than ten minutes old). The drop lands on the composer, which is on screen."},
  {"s": "This file is empty. Nothing was attached.", "c": "INFORMATIONAL", "why": "The Mac's empty-file refusal. tests/attachments.js check 3 renders it."},
  {"s": "This file is larger than 25 MB, the most RichOS takes in one file. Nothing was attached.", "c": "INFORMATIONAL", "why": "The Mac's size refusal, the same 25 MiB ceiling as the phone. tests/attachments.js check 3 renders it for a paste that never crosses the bridge."},
  {"s": "RichOS couldn't open this folder. Nothing was attached.", "c": "ACTIONABLE", "control": "#attach-add", "fixture": null, "why": "Round 51 (\"just add files and folders\"): `MacAttachments::attach_folder` in `mac_attachments.rs` when a dropped or picked folder cannot be resolved or listed (gone, or no permission). `attachments.js` shows it on the tray's line with the folder's name; the plus to pick it again is in the same row, and a drop works too."},
  {"s": "Add files and folders", "c": "CONTROL", "why": "The plus's accessible name and its round 51 tooltip (`#attach-add` aria-label and data-tip, shown in `#composer-tip`). His words: \"keep the plus button … just add files and folders\". tests/input-area.js checks 6b and 8."},
  {"s": "Open the work summary", "c": "CONTROL", "why": "The status line's round 51 tooltip (`.drill-chip` data-tip in `renderDrillChip`, shown in `#composer-tip`); pressing the line opens the work summary. Its name stays the counts plus \"Open the work summary.\" (aria-label). tests/input-area.js check 8."},
  {"s": "is no longer waiting to be sent. Attach it again; your words are still in the box.", "c": "FRAGMENT", "why": "Follows a file's name: the desk no longer holds it (the seven-day sweep, or room made for newer files), so it leaves the tray and nothing is sent. The whole sentence is ACTIONABLE against `#input`, where it is attached again. tests/attachments.js check 5."},
  {"s": "The files in this message add up to more than 100 MB, the most RichOS takes in one message.", "c": "INFORMATIONAL", "why": "The desk's per-message ceiling, shared by the phone and the Mac. On the Mac it follows the file that crossed it; the files already on the composer stay. States the limit only."},
  // Add to chat from the Output panel (Output side panel PRD §12.7, slice S7): a recorded file
  // goes on the same tray through the same desk (`output_attach`), so every refusal above is
  // its refusal too, rendered the same way. tests/attachments.js checks 10–12.
  {"s": "is attached to your next message.", "c": "FRAGMENT", "why": "Follows the file's name (PRD §6.7, 'Action succeeded'): `RichAttachments.addRecorded` answers it once the chip is on the tray, and the Output panel says it in its on-screen notice (`#op-notice`, role=status, slice S6's) and through the conversation's live region. INFORMATIONAL as a whole: it says what was done and asks nothing. Add to chat is the last item of S6's menus (the row's More actions, the file view's More actions and the right-click), through `hooks.menuItems`."},
  // The phone's own wording of the same refusals, now reached through `Origin::Phone`. They are
  // the refusal bodies the phone channel returns to a phone and are never drawn in this window.
  {"s": "RichOS can't take this kind of file yet. Photos, PDFs, text and Office documents work. The file is still on your phone.", "c": "NOT-RENDERED", "why": "`Origin::Phone`: returned to the phone in an upload refusal and drawn by the phone, never in this window."},
  {"s": "This file is empty. Nothing was sent.", "c": "NOT-RENDERED", "why": "`Origin::Phone`: returned to the phone in an upload refusal and drawn by the phone, never in this window."},
  {"s": "This file is larger than 25 MB, the most RichOS takes from a phone. It is still on your phone.", "c": "NOT-RENDERED", "why": "`Origin::Phone`: returned to the phone in an upload refusal and drawn by the phone, never in this window."},
  {"s": "Your Mac is holding too many unsent files from this phone. Send or remove some, then try again.", "c": "NOT-RENDERED", "why": "`Origin::Phone`: returned to the phone in an upload refusal and drawn by the phone, never in this window."},

  // Native phone voice API states.
  {"s": "I could not hear speech in that recording. Your recording is still on your phone.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "I could not transcribe that recording. Your recording is still on your phone.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "I could not understand that recording. Your recording is still on your phone.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "This voice message exceeds the 30-minute sending limit. It has been kept on your phone.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "The recording exceeds the upload limit.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "This recording is not a supported WAV file.", "c": "ACTIONABLE", "control": "#record-start", "fixture": null, "why": "Authenticated phone voice refusal. The native conversation keeps the microphone, queued-message recovery and typed composer available in the same view. Mobile client voice checks cover retained files and no dispatch on cancellation; the Mac renderer does not display this phone API response."},
  {"s": "Audio playback is unavailable. The reply remains in the conversation.", "c": "INFORMATIONAL", "why": "Playback failure leaves the already visible reply readable. No setup action is required to continue the conversation."},
  {"s": "This reply is not available for playback.", "c": "INFORMATIONAL", "why": "Playback failure leaves the already visible reply readable. No setup action is required to continue the conversation."},
  {"s": "Audio playback is unavailable", "c": "UNREACHABLE", "why": "Bridge default for test or unsupported implementations. The production PhoneBridge overrides this method and unsupported capabilities prevent dispatch."},
  {"s": "Speech recognition is unavailable", "c": "UNREACHABLE", "why": "Bridge default for test or unsupported implementations. The production PhoneBridge overrides this method and unsupported capabilities prevent dispatch."},
  {"s": "This reply is too long for audio playback. The complete reply is in the conversation.", "c": "INFORMATIONAL", "why": "The complete reply is already displayed in the conversation. Reading it requires no hidden action or navigation."},
  {"s": "Speech recognition is not ready on this Mac. Whoever set RichOS up needs to prepare it. Your recording is still on your phone.", "c": "NEEDS-SOMEONE-ELSE", "party": true, "fixture": null, "why": "The Mac speech prerequisite needs its operator. The phone retains the recording and its typed composer remains available."},

  // -------------------------------------------------------------------------------------
  // ACTIONABLE
  // -------------------------------------------------------------------------------------
  {
    s: "Anything I'd written is above. Your message is safe: I'll put it back in the box for you.",
    c: "ACTIONABLE",
    control: ".tl-intervention--quiet button.tl-intervention-action",
    fixture: "unknown-turn",
    why: "§14's unknown-outcome card. Offers to restore his message; the button is in the card.",
  },
  {
    s: "This turn was still running the last time RichOS was open and I can't tell you how it ended.",
    c: "ACTIONABLE",
    control: ".tl-intervention--quiet button.tl-intervention-action",
    fixture: "unknown-turn",
    why: "The same card's body. The outcome is unknowable; picking the message back up is his move.",
  },
  {
    s:
      "Not now is fine. I'll leave the message box switched off until you pick one. " +
      "The button to do it stays right there.",
    c: "ACTIONABLE",
    control: "#entity-picker-later",
    fixture: null,
    why:
      "The cost of deferring the first-run company question — the 2026-09-17 nightly's D5. " +
      "First run stacked three sheets and this was the one with no \"Not now\" on it; the " +
      "audit called it \"at least inconsistent and at most a wall\". The control it names is " +
      "the deferral itself, because this sentence is about what pressing THAT does. It is " +
      "modelled on the interview offer, which the audit singled out for saying what its own " +
      "\"Not now\" costs — and the cost here is the opposite one: the question returns, " +
      "because he cannot type until it is answered. Driven by ui/tests/setup.js check 1a, " +
      "which also asserts the composer is still blocked and #composer-choose-company still " +
      "on screen afterwards, so deferring can never become the §21 armed-composer leak.",
  },
  {
    s: "Rich's answer was cut off before he finished.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: "failed-turn",
    why:
      "The renderer's fallback when no interruption or outage record explains an incomplete " +
      "reply, including after a normal close. It speaks about Rich without guessing a cause or " +
      "claiming saved answer text. The original message can be restored with this control.",
  },

  // -----------------------------------------------------------------------------------
  // WHY A TURN ENDED WITHOUT FINISHING — richos-core `interruption.rs`, the nightly's D2
  //
  // `docs/verification/2026-09-17-nightly-1.2.0-20260917.1-onscreen-audit.md` §D2: the
  // published nightly held `Not logged in · Please run /login` in its own ledger and showed
  // the generic card above it — a permanent condition called a snag, a promise about saved
  // work that did not exist, and a retry that could not succeed.
  //
  // `fixture: null` on all five, for the reason the richos-voice rows above it give: these
  // sentences are produced by a CLASSIFIED interruption, which the mock bridge does not
  // reach — it has no lease and therefore no `CognitionError` to classify. They are driven
  // directly, against the real renderer, by `ui/tests/interruption.js`, which asserts each
  // one's control (or its deliberate absence) on the rendered card.
  // -----------------------------------------------------------------------------------
  {
    s: "RichOS couldn't send this to Rich because no Claude account is signed in on this Mac or the sign-in has expired. Open Settings, choose Claude accounts and sign in, then send your message again.",
    c: "ACTIONABLE",
    control: "#set-btn",
    fixture: null,
    why:
      "`InterruptionCause::NotSignedIn`. HIS to fix, which is why it is ACTIONABLE and not " +
      "NEEDS-SOMEONE-ELSE: the account is his and the screen exists. The audit's third " +
      "finding was that the app never mentioned the account at all 'even though the app " +
      "offered to connect one on first run, knows it was declined, and has a working route " +
      "to it'. The control is the Settings button at top right, which is on screen in every view " +
      "this card can appear in, and the sentence itself names the route in words. It was TWO sentences briefly, the second returned by a `route()` method — deleted because under app/crates this registry can only see literals inside a function called `ceo_message`, so a route authored anywhere else would reach his screen while being invisible to the one inventory that asks whether he can act on what he is told.",
  },
  {
    s: "RichOS couldn't send this to Rich because the Claude key or sign-in token set up on this Mac was refused. Sending again won't help until that key or token is replaced.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "The notice names the key or program that must be replaced; this card cannot perform that installation.",
    fixture: null,
    why:
      "`InterruptionCause::CredentialRejected`, and a DIFFERENT class from the sign-in row " +
      "on purpose: the four vendor constants behind it (`Invalid API key`, `Invalid auth " +
      "token`, `Invalid ANTHROPIC_CUSTOM_HEADERS`, `Invalid request header from the " +
      "environment`, read verbatim out of the installed bundle) describe a credential in " +
      "this machine's ENVIRONMENT. Sending him to the account screen would send him " +
      "somewhere that cannot help. It names the party and offers no control, which is the " +
      "honest shape for a state he does not own.",
  },
  {
    s: "RichOS couldn't send this to Rich because Claude Code, which Rich runs on, could not be found on this Mac. Sending again won't help until Claude Code is installed again.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "The notice names the key or program that must be replaced; this card cannot perform that installation.",
    fixture: null,
    why:
      "`InterruptionCause::ProviderMissing` — the 2026-09-17 candidate-walk defect. " +
      "`resolve_claude_bin` used to fall through to a bare `claude` that a Finder-launched " +
      "provider's own replaced PATH could never resolve, and the resulting failure " +
      "(`provider-supervisor.py`'s own `Provider could not start: [Errno 2] No such file or " +
      "directory`) was misclassified as `Transient`, promising a retry that could never work. " +
      "A DIFFERENT class from the credential row above for the same reason that row is " +
      "different from the sign-in row: the CEO's own account is fine, and the fix (installing " +
      "or pointing at Claude Code) is whoever set RichOS up's to make, not his.",
  },
  {
    s: "Stopped, as you asked.",
    c: "INFORMATIONAL",
    fixture: null,
    why:
      "`InterruptionCause::StoppedByCeo`. Nothing failed, so there is nothing to retry and " +
      "no control belongs on the card — a control that hands his words back would dress his own " +
      "deliberate stop as an error. It issues no instruction and asks for nothing.",
  },
  {
    s: "Rich's earlier words in this chat are gone from this Mac, so he can't pick up where you left off. Press Restore my message, then send it again and he will start a new conversation in this chat.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: null,
    why:
      "`InterruptionCause::HistoryGone` (2026-11-01): the chat's saved session record is not on " +
      "this Mac, so the card says the history is gone instead of blaming his sign-in. Asking " +
      "again is honest advice: the next message starts a new session in the same chat, so it " +
      "keeps the card's button like the connection-lost row.",
  },
  {
    s: "RichOS closed before Rich finished this, so it is paused. Write anything in this chat and he picks it back up.",
    c: "ACTIONABLE",
    control: "#input",
    fixture: null,
    why:
      "`InterruptionCause::CutOffByAppEnd`: RichOS ended (a " +
      "crash, a terminate signal) while Rich was answering, and the CEO's standing default is " +
      "that such work stays paused until he writes in that chat. His next message there serves " +
      "the request again ahead of it (`Spine::resume_cut_off`), so the control is the message " +
      "box in the same conversation, and the card draws no Restore my message button, which " +
      "would ask it twice.",
  },
  {
    s: "RichOS lost its connection to Claude Code while Rich was answering, so his answer is incomplete. Press Restore my message, then send it again.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: null,
    why:
      "`InterruptionCause::Transient` — the ONE class where asking again is honest advice, " +
      "and therefore the one that still draws the card's button. It is the positive control " +
      "for the whole change: without a class that keeps the control, 'the sign-in case has " +
      "no button' could just mean the card stopped drawing one. It said 'This usually fixes " +
      "itself' until 2026-10-21, when a new user was shown it on every message of a Mac where it " +
      "never did; the same failure again right after it is `Repeated`, the row below.",
  },
  {
    s: "Rich could not answer again because Claude Code stopped before he replied, so sending again is unlikely to help. Open Settings and choose Claude accounts to check that your account is signed in on this Mac. If it is, press Bust a bug in Settings so we can see what went wrong.",
    c: "ACTIONABLE",
    control: "#set-btn",
    fixture: "interruption-repeated",
    why:
      "`InterruptionCause::Repeated` (2026-10-21, docs/development/failure-classes/" +
      "permanent-failure-told-as-passing.md): the lost connection again, right after the last " +
      "one, with no answer in between. A failure that repeats is not passing, so it offers no " +
      "retry; it names the one place that says whether the account is signed in (Claude " +
      "accounts, which now says Not signed in with Sign in on the card) and the way to report " +
      "it when it is. The Settings button is on screen in every view this card appears in.",
  },
  {
    s: "Rich's answer stopped early and RichOS can't tell you why. Press Restore my message, then send it again.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: null,
    why:
      "`InterruptionCause::Unknown`, the arm a reworded vendor string falls to. ACTIONABLE " +
      "rather than NEEDS-SOMEONE-ELSE because the first thing offered is his and is drawn " +
      "on the card; the named party is the second sentence, for when the first does not " +
      "work. It claims no cause it cannot support and points at no screen that might be " +
      "wrong.",
  },
  {
    s: "Rich stopped before finishing.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: "failed-turn",
    why:
      "The §18 announcement that mirrors the failure card. For a screen-reader user it is the " +
      "only signal, so the card's control must be in the DOM when it fires.",
  },
  {
    s: "Set your name",
    c: "ACTIONABLE",
    control: "#nr-me",
    why:
      "The initials circle's honest unset state at the bottom of the navigation rail (CEO " +
      "correction to round 10.1; moved from the sidebar's foot by round 58). There is no " +
      "user-name preference on a fresh install, so this is what almost every install shows, " +
      "and it is deliberately NOT an invented name or a '??' placeholder. It is the circle's " +
      "tooltip, and the control is the circle itself, which opens the one Settings panel on " +
      "the name field (round 27). Once a name is set the tooltip is the name.",
  },
  {
    s: "Set your name, open Settings",
    c: "ACTIONABLE",
    control: "#nr-me",
    why:
      "The accessible name of the same circle, and for a screen-reader user it is the whole " +
      "message: the person outline is `aria-hidden`. Same control; it names what a press does.",
  },
  {
    s: "I can't hear anything. Check your mic isn't muted, then try again.",
    c: "ACTIONABLE",
    control: "#voice-retry",
    fixture: "voice-no-audio",
    why: "The mic is open and silent. He unmutes, then presses the control this line names.",
  },
  {
    s: "I couldn't record that stop, so I haven't acted on it. Press Stop again and I'll have another go.",
    c: "ACTIONABLE",
    control: "#stop",
    fixture: "working-turn",
    why: "Only reachable with a live turn, which is exactly when syncComposerMode shows Stop.",
  },
  {
    s: "Your messages were not sent. Open New chat in",
    c: "ACTIONABLE",
    control: "#rail-new-thread",
    fixture: null,
    why: "The company draft is back under New chat. restart-scope.js opens that menu and verifies the words and files.",
  },
  {
    s: "Your message was not sent. Return to “” and press Send to try again.",
    c: "ACTIONABLE",
    control: ".nav-thread",
    fixture: null,
    why: "The interpolated title identifies the destination row. restart-scope.js checks both new and restored chats.",
  },
  {
    s: "Your message was not sent. Return to that chat and press Send to try again.",
    c: "ACTIONABLE",
    control: ".nav-thread",
    fixture: null,
    why: "Return to the destination row to edit or resend its draft. The notice names that row when its title is available.",
  },
  {
    s: "I couldn't start that thread just now. Press Talk to Rich to try again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "voice-create-refused",
    why: "A new conversation could not be verified. The mic stayed closed and Talk is still available.",
  },
  {
    s: "I couldn't start that thread just now. Your words are still in the box below. Press Send to try again.",
    c: "ACTIONABLE",
    control: "#send",
    fixture: "thread-create-refused",
    why: "create_thread_in refused. Entity view, sendBlockedReason null, so Send is live.",
  },
  {
    s: "Your words are back in the box below, word for word. Press Send when you want me to try again.",
    c: "ACTIONABLE",
    control: "#send",
    fixture: "not-connected",
    why: "The second half of every refused send. Names the control that retries.",
  },
  {
    s: "I can't find a microphone on this machine. Plug one in and tap ◉ again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "Precise instruction naming ◉, which is #talk-toggle and never hides (index.html:150).",
  },
  {
    s: "I couldn't open the microphone. In System Settings, under Privacy and Security, give RichOS microphone access, then tap ◉ again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "Names the settings pane AND the control to press afterwards.",
  },
  {
    s: "This microphone gives me audio I can't work with. Pick a different one in System Settings, under Sound, then tap ◉ again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "There is no device picker in RichOS, so the instruction names the one that exists.",
  },
  {
    s: "I can't reach the speakers on this machine, so I'll keep answering in text. Plug in headphones or speakers and tap ◉ again if you want me talking.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "Every PlayoutError variant is a missing or unusable output device. Plugging one in is his.",
  },
  {
    s: "I missed the end. Nothing was sent. Please finish the message before sending.",
    c: "ACTIONABLE",
    control: "#input",
    fixture: "shell",
    why: "The recognized words are an editable draft in the chat where Talk began.",
  },
  {
    s: "The microphone is still on. Press Stop talking again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "Stop retains the open stream on failure. The Talk button retries release.",
  },
  {
    s: "The conversation window closed. Press Talk to Rich to start again.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why: "A canceled start needs a fresh press in the reopened window.",
  },
  {
    s: "I didn't catch that. Say it again?",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why:
      "The mic is already open, so the action is simply to speak; ◉ is present either way and " +
      "is the control if he would rather stop.",
  },

  // THE OTHER NO-LEASE CAUSE, and the reason it is ACTIONABLE where the sentence above it is
  // NEEDS-SOMEONE-ELSE. Nothing is signed out here; something was never installed, and the
  // app can install it. ray-opus-a2 met this state on published v1.0.1 and was handed the
  // sentence below instead — "quit and reopen" on a machine with no engine, which the next
  // boot would fail in exactly the same way.
  {
    s: "I can't take that on yet: the RichOS engine isn't on this Mac and that's the part of me that knows how I work. I've put the setting up back on your screen: press Set it up and I'll fetch it. There's nothing to quit and nothing to reopen.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-refused-engine",
    why:
      "He can fix this himself, in one press, without leaving the window. The sheet is " +
      "reopened by the same catch that renders the notice, so the control the sentence " +
      "names is on screen when he reads it.",
  },
  {
    s: "I can't take that on yet: Claude Code isn't on this Mac and that's the program I think with. I've put the setting up back on your screen: press Set it up and I'll fetch it. There's nothing to quit and nothing to reopen.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-refused-claude",
    why: "Same state, other component. A Mac set up once and since had its binary removed.",
  },
  {
    s: "I can't take that on yet: this Mac doesn't have Claude Code or the RichOS engine. Those are what I think with. I've put the setting up back on your screen: press Set it up and I'll fetch them. There's nothing to quit and nothing to reopen.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-refused-both",
    why: "The customer's Mac on the day he installs, after he answers the sheet with 'Not now'.",
  },
  {
    s: "Your words are back in the box below, word for word. They'll be there when the setting up is done.",
    c: "FRAGMENT",
    why:
      "Appended to the three sentences above, and only to those. The ordinary tail names " +
      "Send; this one deliberately does not, because the setup sheet is covering the " +
      "composer at the moment he reads it and an instruction he cannot follow is worse " +
      "than none.",
  },

  // -------------------------------------------------------------------------------------
  // NEEDS SOMEONE ELSE
  // -------------------------------------------------------------------------------------
  {
    s: "RichOS couldn't reach Claude Code, which Rich runs on. Quit RichOS and open it again, then send your message again.",
    c: "ACTIONABLE",
    control: "#send",
    fixture: "not-connected",
    why:
      "Two contexts in one sentence, and both are stated. Quitting and reopening is his and " +
      "needs no control; signing the lease back in is not, and is named as somebody else's. " +
      "Send is required because the same notice restores his words.",
  },
  {
    s: "I can't open this one. It has no entity home: it predates entity scoping and I won't guess which entity this work belongs to. Filing it under the wrong one would mix up two companies' records and that's not a mistake worth risking to save you a question.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "the detail line beneath it, which names whoever set RichOS up",
    control: "#unbound-new-thread",
    fixture: "unbound",
    why: "§21's body. He cannot bind the thread; he can start the work again where it belongs.",
  },
  {
    s: "Filing it under a company is a job for whoever set RichOS up. There is no control for it in the app yet, so it will not sort itself out. Meanwhile the button above starts a fresh thread wherever you say and I'll carry on there.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    control: "#unbound-new-thread",
    fixture: "unbound",
    why: "The line that names the party and points at the way out. 'The button above' must exist.",
  },
  {
    s: "This thread has no entity home: it predates entity scoping and Rich will not guess which entity this work belongs to. An operator must bind it explicitly.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    control: "#unbound-new-thread",
    fixture: "unbound",
    why:
      "The CORE's own wording, relayed verbatim so the screen and the guard cannot drift " +
      "(main.rs:915 <- ledger.rs:52). 'An operator' is the party; the CEO-legible restatement " +
      "follows it in the same paragraph.",
  },
  {
    s: "This thread has no entity home, so I can't take a message in it.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "#unbound-view-detail, in the same view",
    control: "#unbound-new-thread",
    fixture: "unbound",
    why: "The composer-blocked line. Deliberately short; the screen above it carries the who.",
  },
  {
    s: "Send is off for this thread",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "#unbound-view-detail, in the same view",
    control: "#unbound-new-thread",
    fixture: "unbound",
    why:
      "The disabled composer's placeholder. §21: an inviting placeholder over a dead field is " +
      "the composer telling a small lie, so it states the block instead.",
  },
  {
    s: "Needs an entity",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "#unbound-view, which every row in this group opens",
    control: ".nav-group--unbound .nav-thread",
    fixture: "rail-mark",
    why: "The rail group heading. Two words; the destination screen carries the party and the way out.",
  },
  {
    s: "I can't show priorities for this area yet and the area itself is set up inside RichOS rather than in settings. Whoever set RichOS up is the one who changes it. Nothing here needs you.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: "entity-view",
    why:
      "No control, correctly: there is nothing here for him to press. A NEEDS-SOMEONE-ELSE " +
      "state owes a party and a next step, not an affordance, and it closes the loop explicitly.",
  },
  {
    s:
      "I can hear sound, but I'm not getting words out of it. The microphone may be " +
      "picking up the room rather than you. Please say it again closer to the microphone. I'm still listening.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why:
      "`VoiceNotice::SoundButNoWords`, added 2026-09-04. Three utterances in a row came " +
      "back as whisper's documented silence noise, which is the ONE path in the recognizer " +
      "thread that used to produce nothing at all: an utterance in, an eprintln out, and " +
      "the panel still saying \"listening…\". Ray measured 25+ seconds of exactly that on " +
      "published v1.0.0. It is ACTIONABLE: after repeated recognition refusals, it tells the user " +
      "to repeat the message nearer the microphone. The open microphone is the recovery path; " +
      "the voice toggle remains available to switch back to typing.",
  },
  {
    s:
      "That didn't come through as speech, so I haven't sent anything. If you said " +
      "something, please say it again. I'm still listening.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why:
      "ACTIONABLE SINCE 2026-10-21, with its two siblings: a line saying his words may not " +
      "have gone anywhere now says what to do, conditionally (a cough reaches this path " +
      "too), and the open microphone (◉, #talk-toggle) is the control. The class and its " +
      "check: docs/development/failure-classes/lost-input-without-a-next-step.md. The " +
      "history before that change follows. " +
      "`VoiceNotice::HeardNoVoice`, added 2026-09-05. The audio-grounded gate in " +
      "`crates/richos-voice/src/voiced.rs` measured the recording and found no voice in " +
      "it, so whisper was never called and nothing was submitted. It exists because the " +
      "alternative shipped: on 2026-09-04, on published v1.0.1, on the CEO's own Mac, a " +
      "tap on the talk button in a quiet room produced \"1, 2, 3, testing.\" and the app " +
      "SENT IT as his message (ray-opus-a2). " +
      "Two things are load-bearing in the wording. It says nothing was sent, because the " +
      "defect being fixed is the app sending a sentence he never said and a refusal that " +
      "leaves that question open is no better than the drop. And it ends with a status " +
      "rather than \"say it again\": the affordance for repeating himself is the open " +
      "microphone, there is no button to point at, and an imperative with no control is a " +
      "request wearing a status's clothes — the same reason `SoundButNoWords` ends with " +
      "\"Voice is still on.\" It is latched per run of refusals, so it states the refusal " +
      "once and never becomes a drip.",
  },
  {
    s:
      "While I was speaking, I couldn't tell your voice from my own, so if you said " +
      "something just then, it didn't reach me and I haven't sent anything. If you did, " +
      "please say it again now. I'm listening.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why:
      "ACTIONABLE SINCE 2026-10-21. A new user on 1.2.1 got this line right after a failed " +
      "answer (Rich had just spoken the cut-off notice through his speakers) and it ended " +
      "with a status, so it explained a loss and gave no next step. It now says the step, " +
      "conditionally: say it again now. The microphone is open (◉, #talk-toggle, is on " +
      "while voice is on), so the step needs nothing else. What follows is the history of " +
      "the sentence before that change. " +
      "`VoiceNotice::CouldNotListenWhileSpeaking`, added 2026-09-17 for audit-3 §4 #1 and " +
      "REWRITTEN the same day after Ray's candidate-.4 walk proved the first wording false " +
      "on the CEO's own rig. It used to read \"You started talking while I was still " +
      "speaking…\" and it fired at him while he was provably silent: at output volume 85 a " +
      "spoken turn produced it with nobody talking, and the identical turn with the output " +
      "volume set to 0 produced no discard and no notice at all. The single variable was " +
      "whether Rich's own voice was audible in the room. " +
      "THE CODE SAYS THE SAME THING STRUCTURALLY. `push_residual` sets `tainted = speaking " +
      "&& !barged && !confident`, so a tainted discard REQUIRES the canceller to have " +
      "declined to vouch for its residual; when it IS confident the utterance is admitted " +
      "rather than discarded and there is nothing to announce. The old sentence was " +
      "therefore emitted only, and exactly, on the path where the app cannot know whose " +
      "voice it heard — so the accusation was deleted rather than gated behind a condition " +
      "that never occurs. " +
      "EVERY CLAUSE ABOUT THE CEO IS NOW CONDITIONAL (\"if you said something just then\"), " +
      "and what it asserts outright is only what this file can prove: Rich was speaking, the " +
      "two voices could not be separated, and that audio was not used. " +
      "AND IT IS NOT A WARM-UP STATE ON HIS HARDWARE. Measured on his Mac on 2026-09-17 " +
      "(docs/verification/2026-09-17-aec-erle-on-the-ceo-rig.md): Mac mini Speakers out, " +
      "Elgato Wave:3 in, steady-state ERLE of −0.5 to +0.7 dB across five live runs — nothing " +
      "measurably removed — while confidence needs the residual to hold under −52.04 dBFS and " +
      "the microphone reads −42 to −46 dBFS during Rich's speech. A recording of that exact " +
      "path is committed as a test fixture and replays under `cargo test` without reaching " +
      "confidence, so every spoken answer through the speakers produces one of these " +
      "discards. " +
      "It still makes NO capability claim: \"I can't hear you while I'm " +
      "speaking\" would be false twice, because talking over him for 5.008 s cuts him off " +
      "today and a confident canceller admits the utterance outright. It still states the " +
      "consequence, because the failure it explains is the app sending the TAIL of his " +
      "sentence as though it were the whole of it. Its step is \"say it again now\", never \"wait " +
      "until I finish\", which would be an instruction to use the product more carefully to " +
      "work around a limitation. Latched ONCE PER VOICE SESSION (`RefusalNotices`), not " +
      "per run: cleared-on-heard would mean one line after every single spoken answer, " +
      "forever, about a condition nothing he does can change. " +
      "AND SINCE 2026-09-17 IT SPENDS ONE BUDGET WITH THE THREE RECOGNIZER LINES. Ray's " +
      "candidate-.6 walk found THREE cards stacked on the first spoken answer of a voice " +
      "session while the CEO had said nothing, because each of the three latches honored " +
      "\"at most once\" independently, in two different threads. This is the strongest " +
      "sentence in that family, so it is the one that stands and the other two cannot add " +
      "themselves on top of it.",
  },
  {
    s: "I didn't catch that, so I haven't sent anything. Please say it again. I'm still listening.",
    c: "ACTIONABLE",
    control: "#talk-toggle",
    fixture: "shell",
    why:
      "ACTIONABLE SINCE 2026-10-21, with its two siblings: a voice WAS measured, so his words " +
      "are lost unless he says them again, and the line now says so; the open microphone " +
      "(◉, #talk-toggle) is the control. The class and its check: " +
      "docs/development/failure-classes/lost-input-without-a-next-step.md. The history " +
      "before that change follows. " +
      "`VoiceNotice::DidNotCatchThat`, added 2026-09-17 for audit-3 §4 #4. Whisper RAN and " +
      "returned non-speech noise — `(clears throat)` — which `stt::is_meaningful` refuses. " +
      "It closes an ASYMMETRY between the two refusal paths that sit side by side in " +
      "`RecognizerDesk::handle`: the pre-whisper gate in `voiced.rs` spoke on the FIRST " +
      "refusal (`HeardNoVoice`, above), while this path said nothing at all until the THIRD " +
      "in a row (`SoundButNoWords`). So the case where he definitely DID speak — a voice was " +
      "measured, a stronger signal than the pre-whisper path ever has — was the quieter of " +
      "the two. Ray walked it on the CEO's screen at frame `a3-15`: a 2.3 s utterance, and " +
      "\"the window did not change at all\", leaving him unable to tell \"not heard\" from " +
      "\"heard and discarded\" from \"broken\". " +
      "INFORMATIONAL for the reason its two neighbors are: it invents no control, because " +
      "the affordance for saying it again IS the open microphone and there is no button to " +
      "point at — so it ends with a status, in the same three words `HeardNoVoice` ends " +
      "with, rather than an imperative aimed at a reader. It is latched per run of discards " +
      "and cleared by an admitted utterance that was also UNDERSTOOD, so it states the " +
      "discard once and never becomes a drip; at the third discard `SoundButNoWords` takes " +
      "over and this line stands aside, so a run produces two sentences in total and never " +
      "two at once. Since 2026-09-17 it also cannot follow `HeardNoVoice` for one noise " +
      "(audit-5 #8, the double card) or follow the half-duplex line at all: the four share " +
      "one budget and only a STRICTLY stronger sentence replaces the one standing. It rides " +
      "`rich://voice-notice`, not `rich://voice-error`: nothing failed and voice did not " +
      "stop, and the notice listener in main.js is the only one of the four that is not " +
      "suppressed when the voice panel is closed.",
  },

  {
    s: "My ears aren't installed on this machine yet. Whoever set RichOS up adds those. I can still read what you type.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: null,
    why:
      "Needs a real SttError::BinaryNotFound from a live pipeline; the mock bridge does not " +
      "reach richos-voice. The fallback it names (typing) is the composer, always present.",
  },
  {
    s:
      "My speech model isn't on this machine yet. I can fetch it myself now, so I'll offer " +
      "to download it the next time you turn voice on. I can still read what you type.",
    c: "INFORMATIONAL",
    why:
      "SttError::ModelNotFound (stt.rs:112), split from BinaryNotFound's row above on " +
      "2026-09-17 — the nightly QA audit's §D2 — the day it stopped being true that nobody " +
      "but 'whoever set RichOS up' could close this gap. `crate::provision` (landed " +
      "516975db) fetches the model itself, so this one names no party and states what " +
      "happens next instead, phrased like the `Basis::Unmeasured` row above: a retry tied " +
      "to the ◉ voice toggle already on screen, never a command aimed at the reader. Needs " +
      "a real SttError::ModelNotFound from a live pipeline; the mock bridge does not reach " +
      "richos-voice, same as the row above.",
  },
  {
    s: "Something about my hearing changed on this machine and I'd rather not guess at what you said than get it wrong. Whoever set RichOS up can put it right. I can still read what you type.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: null,
    why:
      "`SttError::ToolchainRefused` at stt.rs:74, and DIFFERENT WORDS from the row above on " +
      "purpose — its own comment says why: the transcriber is installed and refused, so " +
      "'not installed yet' would be false and would send whoever helps him to install " +
      "something already there. Same class, same named party, same always-present fallback. " +
      "No fixture for the same reason as its neighbour: the mock bridge does not reach " +
      "richos-voice, so only a live pipeline produces this variant.",
  },
  {
    s: "My voice isn't working on this machine. Whoever set RichOS up would need to look at that. I'll keep answering in text.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: null,
    why: "Same: a real TtsError from a live pipeline, unreachable from the browser harness.",
  },


  // -------------------------------------------------------------------------------------
  // INFORMATIONAL
  // -------------------------------------------------------------------------------------
  {
    s: "Active time from when Rich accepted the message to when the turn ended.",
    c: "INFORMATIONAL",
    why: "The duration row's accessible description. States a measure; asks nothing.",
  },
  {
    s: "Added while Rich was working",
    c: "INFORMATIONAL",
    why: "§9.2's cue on a steering bubble. A fact about ordering.",
  },
  {
    s: "Anything I'd written is above. Nothing of yours was lost.",
    c: "INFORMATIONAL",
    why:
      "§14's card when there is no message to restore. Deliberately carries NO control: a " +
      "that puts nothing back is worse than none.",
  },
  {
    s: "Press Restore my message to put your words back in the box.",
    c: "ACTIONABLE",
    control: ".tl-intervention button.tl-intervention-action",
    fixture: "failed-turn",
    why: "The fallback's note names the restoration control. Pressing it restores the original text without sending it.",
  },
  {
    s: "How long it ran was not recorded: the turn ended without writing an end time.",
    c: "INFORMATIONAL",
    why: "A statement about what the ledger holds. Nothing anyone can do.",
  },
  {
    s: "How long this took was not recorded.",
    c: "INFORMATIONAL",
    why: "A completed turn whose activeMs never made it to disk. Nothing recovers it after the fact.",
  },
  {
    s: "This turn was still running when RichOS last closed and nothing recorded how it ended.",
    c: "INFORMATIONAL",
    why: "The duration row's tooltip. The card beneath it is where the action lives.",
  },
  {
    s: "I've noted that you stopped this. I couldn't interrupt the work already in flight, so it may finish on its own, but nothing new will start.",
    c: "INFORMATIONAL",
    why:
      "Reports a durable fact and claims nothing further. Correctly offers no control: the stop " +
      "IS recorded, and pressing it again would change nothing.",
  },
  {
    s: "Your stop is recorded. Rich is letting go of this turn.",
    c: "INFORMATIONAL",
    why: "The stopping row's description. In flight; nothing to press.",
  },
  { s: "You stopped it", c: "INFORMATIONAL", why: "§6.1's attribution label." },
  { s: "You stopped it.", c: "INFORMATIONAL", why: "The §18 announcement of the same." },
  {
    s: "Stopped before it finished",
    c: "INFORMATIONAL",
    why: "The duration label. The failure card renders beside it and carries the control.",
  },
  {
    s: "Rich started working",
    c: "INFORMATIONAL",
    why: "§18's once-per-turn announcement.",
  },
  { s: "Rich is speaking", c: "INFORMATIONAL", why: "Voice state. #voice-barge-in sits beside it anyway." },
  { s: "Rich reached out", c: "INFORMATIONAL", why: "§5.2 proactive marker." },
  {
    s: "The spawn was accepted. Nothing has reported back yet.",
    c: "INFORMATIONAL",
    why:
      "Worker state note. FLAGGED FOR URBAN, not changed here: 'spawn' is machinery vocabulary " +
      "on a §7.2 surface the CEO reads, and that is a copy decision, not an affordance defect.",
  },
  {
    s: "This run is open: no end has been recorded for it.",
    c: "INFORMATIONAL",
    why: "Worker state note.",
  },
  {
    s: "This run has ended. Nothing recorded whether the work finished, stopped or failed, so I'm not going to call it either way.",
    c: "INFORMATIONAL",
    why: "The `unknown` worker note. Refuses a verdict; asks nothing.",
  },
  {
    s: "This run has ended. Nothing recorded whether the work finished, was cut short or failed, so I'm not going to call it either way.",
    c: "INFORMATIONAL",
    why: "The inspector's copy of the same statement.",
  },
  {
    s: "This run was first seen already underway, so no display name was recorded for it.",
    c: "INFORMATIONAL",
    why: "Explains an absent name.",
  },
  {
    s: "This worker reported a state RichOS does not know how to read.",
    c: "INFORMATIONAL",
    why: "The unrecognized-state fallback. Nothing for the CEO to do about a protocol surprise.",
  },
  {
    s: "I don't have this worker's brief or its output. The files it touched are in Output.",
    c: "INFORMATIONAL",
    why:
      "§7.2's honest empty pane, shortened by the Output side panel PRD (§12.10) to what is still " +
      "true once the output record exists: the files a worker touched are listed under its name in " +
      "the Output panel, one click away on the Output buttons. Nothing for the CEO to do.",
  },

  // ---- THE OUTPUT PANEL (Output side panel PRD §6, slice S4; `output-panel.js`) -------------
  // `tests/output.js` renders every one of these. The shell's own sentences that the panel also
  // shows (`MISSING`, `RECORD_UNREADABLE` in `src-tauri/src/output_files.rs`) are S3's rows.
  {s: "Output: nothing produced yet in this thread", c: "CONTROL", why: "The accessible name of both Output buttons (`#out-top`, `#out-bottom`) on a thread with no recorded files; with files it is `Output — N files from this thread`. Pressing either opens the panel."},
  {s: "Everything this thread produced (⌘⇧O)", c: "CONTROL", why: "The pointer tooltip of both Output buttons, naming the shortcut. The name is the aria-label, never this (control-names.js)."},
  {s: "Close the output panel", c: "CONTROL", why: "The accessible name of the panel's ✕ (`#op-close`)."},
  {s: "All output ·", c: "CONTROL", why: "The head of the file view's way back to the list (`#of-back`), followed by the thread's file count."},
  {s: "Wrote 1 file", c: "CONTROL", why: "The turn's own *Wrote N files* button in its duration row; it opens the Output panel on that turn's group. `Wrote N files` for more than one."},
  {s: "Everything written here, newest first.", c: "INFORMATIONAL", why: "The panel's subline under `N files from this thread`. It describes the list; it asks nothing."},
  {s: "Nothing produced yet", c: "INFORMATIONAL", why: "The panel's title on a thread that produced no file, beside the empty sentence. Nothing to do: the list fills as files are written."},
  {s: "No longer where it was written", c: "INFORMATIONAL", why: "A recorded file that is not at its path now (§4.6): the dimmed row's line, and the file view's subline. The file view's sentence (S3's `MISSING`) says what he can do, and it is his choice."},
  {s: "from this thread", c: "FRAGMENT", why: "Follows `N files` (or `1 file`) in the panel's title, the buttons' names and the count announcement."},
  {s: "no longer where", c: "FRAGMENT", why: "Part of the panel title's `· N no longer where it was written` (or `they were`), when any recorded file is missing. INFORMATIONAL as a whole."},
  {s: "has produced a file yet. The moment Rich or the team writes one, it is listed here and the count on the Output button says so.", c: "FRAGMENT", why: "The tail of the empty sentence, after `Nothing in <thread>`. INFORMATIONAL as a whole: it says when the list will fill and asks nothing."},
  // ---- GIT IN OUTPUT (Git view PRD v5) --------------------------------------------------------
  {s: "Filter by filename", c: "CONTROL", why: "Accessible name and placeholder for the Files search input (#op-filename-filter)."},
  {s: "View Changes for", c: "FRAGMENT", why: "Accessible name prefix for the View Changes button. The recorded filename completes the label."},
  {s: "No matching filenames.", c: "INFORMATIONAL", why: "Reports that the current filename filter matches no rows. The filter stays visible."},
  {s: "No verified earlier version to compare.", c: "INFORMATIONAL", why: "The ordinary file preview stays open when the earlier version cannot be verified."},
  {s: "Choose a chat to open Git.", c: "ACTIONABLE", control: ".nav-thread", fixture: null, why: "The Git command has no active chat binding. The chat rail supplies the thread selection."},
  {s: "Git is unavailable for this chat.", c: "INFORMATIONAL", why: "The active chat has no Git context available. Output returns to Files."},
  {s: "This chat has no connected company.", c: "INFORMATIONAL", why: "There is no connected company to supply repositories for the active chat."},
  {s: "The active chat changed.", c: "INFORMATIONAL", why: "The request belonged to a chat the user has left."},
  {s: "This chat’s Git record is too large to display.", c: "INFORMATIONAL", why: "The bounded Git request returns to the existing Files view."},
  {s: "Git could not appear in this window.", c: "INFORMATIONAL", why: "Reports a native panel placement failure. Output returns to Files."},
  {s: "Git could not use that window area.", c: "INFORMATIONAL", why: "Reports an unavailable panel area after the desktop shell rejected its bounds."},
  {s: "The Git view requires macOS.", c: "NOT-RENDERED", why: "Defensive non-macOS command response. The shell hides the Git entry when the native pane is unavailable."},
  // ---- THE OUTPUT PANEL'S PREVIEWS (Output side panel PRD §7, slice S5; `output-panel.js`) -------
  // `tests/output.js` renders every one of these. The §6.7 sentences the viewer shows verbatim from
  // `output_preview` are the shell's rows (`MISSING`, `LINKED`, `NOT_A_FILE` below, and the
  // `too_large` / `no_preview` / `read_failed` sentences `output_files.rs` builds with format!).
  {s: "I couldn't show this file here.", c: "FRAGMENT", why: "The head of `I couldn't show this file here. Open in <app> has it.` (or `Open has it.` when Launch Services names no app), said in the file view when the webview could not draw a picture, a page or a recording the shell served. INFORMATIONAL as a whole: it states the outcome and where the file opens; the Open control is S6's, and nothing here asks him to act. `tests/output.js` renders it."},
  {s: "Showing the first 2 MB", c: "INFORMATIONAL", why: "Under a Markdown or text preview the shell capped at 2 MiB (§7, §6.9: a cap, not a page). States how much is shown; asks nothing. `tests/output.js` renders it."},
  {s: "Showing the first", c: "FRAGMENT", why: "The head of `Showing the first 200 rows` under a CSV the shell capped at 200 rows (§7). INFORMATIONAL as a whole. `tests/output.js` renders it."},
  {s: "Preview or source", c: "CONTROL", why: "The accessible name of the Preview | Source switch's group in the file view's tools row (§6.4, §11 row 11), for Markdown and plain text."},
  {s: ", the first rows", c: "FRAGMENT", why: "The tail of the accessible name of a CSV preview's scrolling table region, `<file name>, the first rows`. Read by a screen reader as the region's name; asks nothing."},
  {s: "The first page of", c: "FRAGMENT", why: "The head of the alt text of a QuickLook rendition, `The first page of <file name>` (§7: a rendition is one image of the first page). Read by a screen reader in place of the picture; asks nothing."},
  {s: "Rich text document", c: "INFORMATIONAL", why: "The first part of a QuickLook rendition's facts line for an .rtf file, beside `Word document`, `Pages document`, the spreadsheets and presentations (§6.4's facts line, §7). Names the kind; asks nothing."},
  {s: "· also written earlier in this thread", c: "FRAGMENT", why: "Appended to the file view's subline when the file's first witnessed write was in an earlier turn. INFORMATIONAL."},
  {s: "Between turns ·", c: "FRAGMENT", why: "The tooltip of the group of files written outside any turn, followed by the time. The group's visible head is `Between turns`. INFORMATIONAL."},

  // ---- THE WIDE PULL (Output side panel PRD §9, slice S9; `output-panel.js` "THE WIDE PULL") -----
  // `tests/output.js` renders every one of these ("stop and snap", "keys", "the pill", "the
  // floating composer is THE composer").
  {s: "Output panel width", c: "CONTROL", why: "The accessible name of the panel's divider (`#op-resizer`, role separator): drag it or use ← → End Home; its value says the width, the stop and open completely."},
  {s: "Drag to resize; pull past the stop to open it completely", c: "CONTROL", why: "The divider's pointer tooltip. The name is the aria-label, never this (control-names.js)."},
  {s: "Show the conversation (⌘⇧O closes the panel)", c: "CONTROL", why: "The pointer tooltip of the ‹ <thread> pill shown while the panel is open completely; the pill brings the conversation back at the stop."},
  {s: "Show the conversation", c: "CONTROL", why: "The accessible name of the ‹ <thread> pill (`#op-conv`), followed by ` — <thread>`; pressing it brings the conversation back at the stop."},
  {s: "pixels, at the stop; pull on to open it completely", c: "FRAGMENT", why: "The divider's spoken value at the stop, after the width in pixels. INFORMATIONAL as a whole: it says where the divider is and what pulling on does; the divider itself is the control."},
  {s: "Open completely. The conversation is one click back and closing the panel brings it all back.", c: "INFORMATIONAL", why: "Announced once in the polite live region when the pull opens the panel completely (round 17.1's notice). It names the ways back, which are on screen (the pill and ×); nothing is asked."},
  {s: "The conversation is back.", c: "INFORMATIONAL", why: "Announced once in the polite live region when the conversation returns from open completely. Nothing to do."},
  {
    s: "I'm Rich, your chief of staff. Tell me what you're working on and I'll take it from there.",
    c: "INFORMATIONAL",
    why:
      "First-run greeting. An invitation, not a state he could change, and it names the " +
      "control it invites (#input).",
  },
  {
    s: "You can type or tap ◉ to talk to me.",
    c: "INFORMATIONAL",
    why:
      "The voice half of the first-run greeting, SPLIT OFF on 2026-09-04 and appended only " +
      "when `voice_readiness` says this machine can transcribe. It was one sentence with " +
      "the line above, and on a fresh Mac with no speech model it named a control that " +
      "opened a hot microphone, said \"listening…\" and never transcribed. A sentence that " +
      "names a control is a promise the control works, so it is now withheld with the " +
      "control rather than shipped beside its absence.",
  },
  {
    s: "Talking out loud needs the desktop app. Here in the preview, type to me.",
    c: "INFORMATIONAL",
    why:
      "Browser-preview only: reachable solely when Bridge.isMock. Never renders in the shipped " +
      "app, and the composer it points at is on screen.",
  },
  { s: "Edited a file", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Ran a command", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Set up the environment", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Updated a thread", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Used an integration", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Used the web", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "Viewed an image", c: "INFORMATIONAL", why: "§5.3 activity rollup label." },
  { s: "name not recorded", c: "INFORMATIONAL", why: "Worker chip qualifier." },
  { s: "outcome not recorded", c: "INFORMATIONAL", why: "Worker chip qualifier." },
  { s: "Time spent working", c: "INFORMATIONAL", why: "Inspector field label." },

  {
    s: "Shown at the bottom of the navigation rail, with your initials.",
    c: "INFORMATIONAL",
    why:
      "Sits under the 'Your name' field and says what setting it does. It is not a request — " +
      "the imperative is on the rail row that sent him here, and this line is the consequence " +
      "of the field he is already looking at.",
  },

  // -------------------------------------------------------------------------------------
  // CONTROL — the string is an affordance, not a state that needs one
  // -------------------------------------------------------------------------------------
  { s: "+ New chat or company", c: "CONTROL", why: "#rail-new-thread since round 32: opens #new-chat-menu." },
  {
    s: "New chat or company",
    c: "CONTROL",
    why: "The accessible name of #new-chat-menu, the button's own menu (index.html and openNewChatMenu); it names the control he opened.",
  },
  {
    s: "No chats yet",
    c: "INFORMATIONAL",
    why: "Under a company with no chats in the rail (round 32). Nothing is asked of him; the heading's plus starts one.",
  },
  {
    s: "menu new-chat-menu is-form",
    c: "NOT-RENDERED",
    why: "A class list main.js sets on #new-chat-menu when it shows the company form; never text on screen.",
  },
  {
    s: "nav-thread-row is-draft is-active",
    c: "NOT-RENDERED",
    why: "A class list main.js sets on a new chat's \"New chat\" row in the rail; never text on screen.",
  },
  { s: "Start a new thread instead", c: "CONTROL", why: "#unbound-new-thread — §21's way out." },
  {
    s: "Restore my message",
    c: "CONTROL",
    why:
      "`timeline.js`'s RETRY_LABEL — the one control on both intervention cards. It read " +
      "\"Pick it back up\" until the 2026-09-17 nightly's D6 measured what pressing it did: " +
      "his text went back in the composer, with no new turn and no log line. The behavior " +
      "is right (resending spends his subscription and starts work, so it is his to " +
      "trigger) and the words were the defect, so the label is now what it does.",
  },
  { s: "Jump to latest", c: "CONTROL", why: "#jump-latest accessible name." },
  { s: "Close worker details", c: "CONTROL", why: "#inspector-close accessible name." },
  { s: "open worker details", c: "CONTROL", why: "Worker chip accessible name." },
  { s: "Copy Rich's message", c: "CONTROL", why: "Copy button accessible name." },
  { s: "Copy your message", c: "CONTROL", why: "Copy button accessible name." },
  { s: "Hide what Rich did.", c: "CONTROL", why: "Duration-row disclosure accessible name." },
  { s: "Show what Rich did.", c: "CONTROL", why: "Duration-row disclosure accessible name." },
  { s: "Show what Rich did:", c: "CONTROL", why: "Collapsed-summary button accessible name." },
  {
    s: "<kbd>Enter</kbd> to save · <kbd>Esc</kbd> to cancel",
    c: "ACTIONABLE",
    control: ".nav-rename-input",
    fixture: null,
    why: "Round 35's hint under a chat's rename field (main.js `startRename`): the two keys that end the rename, pressed in the field directly above it.",
  },
  {
    s: 'A chat needs a name.<span class="nav-rename-sub"><kbd>Esc</kbd> keeps the old one.</span>',
    c: "ACTIONABLE",
    control: ".nav-rename-input",
    fixture: null,
    why: "Round 35's refusal of an empty title (main.js `refuseRename`), under the field it refuses: he types a name there, or presses Esc in it to keep the old one.",
  },
  { s: "Restore from archive", c: "CONTROL", why: "Thread overflow menu item." },
  { s: "Entities and threads", c: "CONTROL", why: "#rail accessible name." },
  { s: "Left navigation width", c: "CONTROL", why: "#rail-resizer accessible name." },
  { s: "Hide the sidebar", c: "CONTROL", why: "#rail-toggle accessible name while the sidebar shows (output side-panel PRD §8, S8); `setRailOpen` keeps it true." },
  { s: "Hide the sidebar (⌘⇧S)", c: "CONTROL", why: "#rail-toggle title while the sidebar shows, naming its shortcut (S8)." },
  { s: "Show the sidebar", c: "CONTROL", why: "#rail-toggle accessible name while the sidebar is away (S8): the way back, always in the conversation's header." },
  { s: "Worker panel width", c: "CONTROL", why: "#inspector-resizer accessible name." },
  { s: "Under the hood", c: "CONTROL", why: "Slide-over title and its trigger." },
  { s: "back to Rich", c: "CONTROL", why: "#slideover-close." },
  { s: "How much should Rich interrupt you?", c: "CONTROL", why: "The interruption choice's title over its radios, in the Settings panel's Working with Rich column (round 27)." },
  { s: "Only when it's urgent", c: "CONTROL", why: "Assertiveness radio label." },
  { s: "Play its sound", c: "CONTROL", why: "The splash screen's sound switch in the Settings panel's foot band: a checkbox label, and the control IS the state. Until 2026-11-14 this row was the splash's off switch (\"Show it when RichOS starts\"); the CEO took that switch away and gave the row to the sound." },
  { s: "Oxford comma: OFF", c: "CONTROL", why: "The Oxford comma switch's heading while it is off (CEO 2026-10-19, round 33; settings-button.js): the label of the switch beside it, and the control IS the state." },
  { s: "Oxford comma: ON", c: "CONTROL", why: "The same switch's heading while it is on (CEO 2026-10-19): the label of the switch beside it." },
  {
    s: 'Oxford comma AKA serial comma is what some style guides place before "and" and "or". RichOS recommends to keep that nuisance off.',
    c: "INFORMATIONAL",
    why: "His explainer under the Oxford comma switch, word for word (CEO 2026-10-19): it says what the switch above it is, and the switch is the control.",
  },
  { s: "Use ↑ or ↓ to choose a company, then press Return.", c: "CONTROL", why: "Keyboard instructions for the company list directly below." },
  { s: "Which company is this work in?", c: "CONTROL", why: "Entity picker title over its list. \"company\", never \"entity\" — Ray candidate-.11 §3.5." },
  { s: "Talk to Rich", c: "CONTROL", why: "#talk-toggle title." },
  {
    s: "Message to Rich",
    c: "CONTROL",
    why:
      "#input's accessible name — candidate-.2 defect #7. The box had none and fell back to " +
      "its PLACEHOLDER, which is state: it reads 'Send is off until I know the company' while " +
      "a company block is up, so the control was renamed underneath a screen-reader user as " +
      "the app changed condition. The name holds still now and the placeholder carries the " +
      "state. Not 'Talk to Rich', which is #talk-toggle's name three rows up: two controls " +
      "with one name is the thing a screen reader cannot tell apart.",
  },
  { s: "Talk to Rich…", c: "CONTROL", why: "#input idle placeholder." },
  { s: "Type here… OR…", c: "CONTROL", why: "Round 51: line one of the empty box's placeholder (#composer-hint), drawn over #input while it is empty and taking words; the box is the control and the caret is already in it. tests/input-area.js check 1." },
  { s: "Click to talk to Rich.", c: "CONTROL", why: "Round 51: line two of the empty box's placeholder, after the arrow; the real #talk-toggle sits in front of it. tests/input-area.js check 1." },
  { s: "Add context or steer Rich…", c: "CONTROL", why: "#input working placeholder (§9.2)." },

  // -------------------------------------------------------------------------------------
  // FRAGMENT — half of a composed sentence, never rendered alone (blind spot B1)
  // -------------------------------------------------------------------------------------
  {
    s: "Everything I'm holding for",
    c: "FRAGMENT",
    why: "Entity overview line, completed with the entity name.",
  },
  {
    s: "Nothing here yet. I'll keep work for",
    c: "FRAGMENT",
    why: "Empty-entity line, completed with the entity name and 'in this area.'",
  },
  { s: "in this area.", c: "FRAGMENT", why: "The tail of the empty-entity line." },
  { s: "Talk to Rich about", c: "FRAGMENT", why: "Composer scope prefix, completed with the entity name." },
  {
    s: "I couldn't get that to my desk just now and nothing is running.",
    c: "FRAGMENT",
    why:
      "The generic first half of a refused send, used only when the backend supplied no " +
      "sentence of its own. Always rendered followed by the 'back in the box' half, which is " +
      "classified ACTIONABLE and carries the control.",
  },
  {
    s: "Press Stop again and I'll have another go.",
    c: "FRAGMENT",
    why: "Appended to the backend's own sentence in the failed-stop notice.",
  },
  // A PRESSED BUTTON'S SEND THAT WAS REFUSED (product hunt 2026-10-15, finding 14). The only
  // caller that passes `send(…, { pressed })` is `startFirstRunInterview` (main.js), with the
  // label of `#first-run-start` ("Start onboarding" / "Resume onboarding"), so each
  // sentence below is completed with that label. His words never go in the box: `send`
  // returns false and the caller re-renders the first-run offer (`renderFirstRunNotice`),
  // which sits inside `#conversation`, so the button the sentence names is back in the same
  // view. Each whole sentence is ACTIONABLE against `#first-run-start`.
  {
    s: "I couldn't start that thread just now. Press",
    c: "FRAGMENT",
    why:
      "Head of `#composer-blocked`'s line when creating the thread for a pressed button failed: " +
      "'I couldn't start that thread just now. Press <label> to try again.' ACTIONABLE as a " +
      "whole against `#first-run-start`, which the refused send brings back.",
  },
  {
    s: "to try again.",
    c: "FRAGMENT",
    why: "Tail of the same `#composer-blocked` line, after the pressed button's label.",
  },
  {
    s: "again when the setting up is done.",
    c: "FRAGMENT",
    why:
      "Tail of the local notice when a pressed button's send was refused while setup still " +
      "asks for something: '<reason> Press <label> again when the setting up is done.' The " +
      "setup ask is opened beside it (`maybeAskAboutSetup`). ACTIONABLE as a whole against " +
      "`#first-run-start`, which the refused send brings back.",
  },
  {
    s: "when you want me to try again.",
    c: "FRAGMENT",
    why:
      "Tail of the same local notice with nothing left to set up: '<reason> Press <label> when " +
      "you want me to try again.' ACTIONABLE as a whole against `#first-run-start`, which the " +
      "refused send brings back.",
  },
  { s: "You stopped after", c: "FRAGMENT", why: "Completed with a duration." },
  { s: "Set up the environment ( steps)", c: "FRAGMENT", why: "Template hole: the step count." },
  { s: "Used the web times", c: "FRAGMENT", why: "Template hole: the count." },
  { s: "Worked ( steps)", c: "FRAGMENT", why: "Template hole: the step count." },
  {
    s: "What Rich did",
    c: "CONTROL",
    why:
      "The label of a turn's disclosure button (`.tl-duration-btn`, timeline.js " +
      "`renderDurationRow`) when the turn has work to show and no measured time: it names what " +
      "the button opens instead of reading 'Worked' (product hunt 2026-10-15, finding 13).",
  },
  { s: "are no longer running", c: "FRAGMENT", why: "Worker group verb, completed with names." },
  { s: "is no longer running", c: "FRAGMENT", why: "Worker group verb, completed with a name." },
  { s: "Click to stop talking · headphones recommended", c: "CONTROL", why: "Round 51: line two of the listening panel (`.voice-talk-line`), after the arrow; the pressed #talk-toggle in front of it ends voice. tests/input-area.js check 5 and check 7." },


  // -------------------------------------------------------------------------------------
  // THE CORRECTION DESK (§7 "ask, never infer") — RICH-TODOs row 5b
  //
  // Two families on one surface, and the classification turns on a distinction the desk
  // itself is built around: `loro_available` false is a statement about THIS INSTALL that
  // nobody in the app can change (NEEDS-SOMEONE-ELSE), while a desk that is present and
  // did not answer is transient and carries a retry (ACTIONABLE). Rendering either as an
  // empty list would say "nothing to correct", which is the one thing neither means.
  // -------------------------------------------------------------------------------------
  {
    s: "This install has no company memory it can write to, so there is nothing to read or correct here. That is a statement about this install, not about what is recorded.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "Switching that on is a job for whoever set RichOS up. There is no control for it in here.",
    fixture: "corrections-off",
    why:
      "The loro desk's own refusal (main.rs, `desk()`), relayed verbatim and never reworded. " +
      "It names no party by itself, so the surface appends the owner line in the SAME " +
      "paragraph rather than paraphrasing the backend — the backend says what is missing, " +
      "the UI says who can do something about it, and neither guesses the other's half.",
  },
  {
    s: "I can't record corrections right now: my correction log could not be opened. Nothing you say is being lost from the conversation itself.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "Switching that on is a job for whoever set RichOS up. There is no control for it in here.",
    fixture: "corrections-off",
    why: "The spoken desk's refusal (main.rs, `spoken_desk()`), same relay and same owner line.",
  },
  {
    s: "Switching that on is a job for whoever set RichOS up. There is no control for it in here.",
    c: "NEEDS-SOMEONE-ELSE",
    fixture: "corrections-off",
    why:
      "The owner half of both sentences above, and the only part of an unavailable desk this " +
      "UI authors. It names the party the regex requires and promises no control, because " +
      "configuring a corpus or a service binary is not reachable from any screen in the app.",
  },
  {
    s: "I couldn't read that just now. Nothing has changed.",
    c: "ACTIONABLE",
    control: ".desk-broke:not([hidden]) .desk-btn",
    fixture: "corrections-read-failed",
    why:
      "The other unavailable state: the desk said it was there (`loro_available` true) and " +
      "then a read refused. Transient in the common case, so the retry sits inside the block; " +
      "where the reason is NOT transient the backend's own sentence renders directly beneath " +
      "and names its owner (see the entity row above).",
  },
  {
    s: "Nothing about the company record is waiting on you.",
    c: "INFORMATIONAL",
    fixture: "corrections-empty",
    why:
      "A readable desk with nothing pending — and it renders ONLY when the read succeeded, " +
      "which is why it is a different element from the two unavailable states rather than " +
      "the same empty list serving all three.",
  },
  {
    s: "No word is waiting on you.",
    c: "INFORMATIONAL",
    fixture: "corrections-empty",
    why: "The spoken half of the same fact, under its own availability check.",
  },
  {
    s: "What I believe",
    c: "INFORMATIONAL",
    fixture: "corrections",
    why: "Section heading over the loro family — what the company record says, in the CEO's terms rather than 'loro'.",
  },
  {
    s: "Words I may have got wrong",
    c: "INFORMATIONAL",
    fixture: "corrections",
    why: "Section heading over the spoken family — a word Rich mis-transcribed, not a belief.",
  },
  {
    s: "Never ask again",
    c: "ACTIONABLE",
    control: ".desk-suppressed:not([hidden]) .desk-btn--lift",
    fixture: "corrections-loro-never",
    why:
      "§7 requires the suppression list to be inspectable 'or a term silently refuses to " +
      "learn with no way to see why', and a list you can see and cannot clear is only half " +
      "of that. Every row under this heading carries its own lift button, so the heading is " +
      "classified by what the CEO can still do about what is under it.",
  },
  {
    s: "Because you said:",
    c: "INFORMATIONAL",
    fixture: "corrections",
    why:
      "Labels the CEO's OWN words — the loro proposal's `why`, or the utterance the spoken " +
      "trigger fired on. A correction with no stated reason is the shape an inferred one " +
      "takes, so this label is what makes the difference visible on the card.",
  },
  {
    s: "What would be written, exactly:",
    c: "INFORMATIONAL",
    fixture: "corrections",
    why:
      "Labels the writer's own `--dry-run` bytes. 'Exactly' is a claim the card can make " +
      "because the preview is `WriteOutput.text` and not a description of it " +
      "(`correction.rs:366-369`).",
  },
  {
    s: "Yes, that's right",
    c: "CONTROL",
    fixture: "corrections",
    why: "The confirm button on a loro proposal — the only path in this application to a loro write.",
  },
  {
    s: "Never ask about this record",
    c: "CONTROL",
    fixture: "corrections",
    why: "§7's third outcome on a loro proposal: suppress this ref, on a list that reads back and lifts.",
  },
  {
    s: "Show me what's on record now",
    c: "CONTROL",
    fixture: "corrections",
    why:
      "`loro_show_record`. Reading is not correcting (`correction.rs:592-595`), so it needs " +
      "no proposal — and it is absent on an append, where there is no prior record to show.",
  },
  {
    s: "Yes, learn it",
    c: "CONTROL",
    fixture: "corrections",
    why: "The confirm button on a spoken candidate — the only path from a staged pair to the vocabulary.",
  },
  {
    s: "Never ask about this term",
    c: "CONTROL",
    fixture: "corrections",
    why: "§7's third outcome on a spoken candidate.",
  },
  {
    s: "Ask about this again",
    c: "CONTROL",
    fixture: "corrections-loro-never",
    why: "Lifts one suppression. The half of 'inspectable' that a read-only list would be missing.",
  },
  {
    s: "Done. That's what I have on record now.",
    c: "INFORMATIONAL",
    fixture: "corrections-written",
    why:
      "The confirmed write landed. Said only when the returned proposal is in state `written` " +
      "— never optimistically, because the same call can come back `failed`.",
  },
  {
    s: "I said yes to that and the write didn't land, so nothing changed. Here is exactly what my writer said:",
    c: "INFORMATIONAL",
    fixture: "corrections-write-failed",
    why:
      "He confirmed and the writer refused. Nothing to press: `confirm` refuses a proposal " +
      "that is not awaiting an answer (`correction.rs:541`), so the card is spent. The " +
      "writer's own sentence follows verbatim on the next line and is often an instruction to " +
      "HIM ('that is a PROSE section — edit the page'), which is exactly why it is relayed " +
      "rather than reworded.",
  },
  {
    s: "Left it alone. I'll ask again if it comes up.",
    c: "INFORMATIONAL",
    fixture: "corrections-loro-declined",
    why:
      "§7: a plain decline is NOT permanent, because a decline is ambiguous — not a record / " +
      "not now / misclicked — while a repeat is the evidence. The sentence says so rather " +
      "than letting him assume he has settled it.",
  },
  {
    s: "I won't ask about that record again. It's in the list below if you change your mind.",
    c: "ACTIONABLE",
    control: "#desk-loro-suppressed-list .desk-btn--lift",
    fixture: "corrections-loro-never",
    why:
      "A permanent decline that vanished would be a lost correction. It names where the " +
      "suppression went, and the lift control is in that list in the same view.",
  },
  {
    s: "Learned. I'll write it that way from now on.",
    c: "INFORMATIONAL",
    fixture: "corrections-learned",
    why: "`LearnOutcome.changed` true — the pair reached the vocabulary.",
  },
  {
    s: "I already had that one, so nothing changed.",
    c: "INFORMATIONAL",
    fixture: "corrections-already-knew",
    why:
      "`changed: false` — the vocabulary already knew the pair. A DIFFERENT fact from a " +
      "refusal, and `staging.rs:141-144` says he is entitled to both, so the two are not " +
      "collapsed into one cheerful sentence.",
  },
  {
    s: "Left it alone. I'll ask again the next time you say it.",
    c: "INFORMATIONAL",
    fixture: "corrections-spoken-declined",
    why:
      "The spoken half of the same outcome, and more specific because §7 is more specific " +
      "for words: re-ask on the very next repeat, no threshold and no cool-off, because " +
      "repetition IS the evidence and waiting dilutes it.",
  },
  {
    s: "I won't ask about that word again. It's in the list below if you change your mind.",
    c: "ACTIONABLE",
    control: "#desk-spoken-suppressed-list .desk-btn--lift",
    fixture: "corrections-spoken-never",
    why: "The spoken suppression, and its way back out, in the same view.",
  },
  {
    s: "Back on the table. I'll ask about it if it comes up again.",
    c: "INFORMATIONAL",
    fixture: "corrections-lifted",
    why:
      "A suppression was lifted. It promises a future ask rather than an immediate one, " +
      "because nothing here re-proposes — something has to raise the correction again.",
  },

  // -------------------------------------------------------------------------------------
  // THE FEEDBACK CHANNEL (`feedback.rs`) — the local half, made reachable
  //
  // Almost every sentence on this surface comes from the BACKEND (`feedback_wording`,
  // `feedback_taxonomy`), and `feedback.rs` holds them as constants precisely so a UI
  // cannot paraphrase them — which is why the question, the four key labels, the report
  // offer, the disclosure heading and every term's sentence appear in NO row below. They
  // are not in this inventory because they are not in `index.html`, `main.js` or the
  // command layer; they are projections of one module's constants, and `feedback.js` joins
  // each of them to a fixture a cargo test regenerates from the live Rust values.
  //
  // What IS below is the small amount this surface genuinely authors: four group legends,
  // four button labels, three outcome sentences, two history labels, one section heading,
  // one empty line, and the three refusals the command layer writes.
  // -------------------------------------------------------------------------------------
  {
    s: "I can't keep an answer right now: the file I record them in wouldn't open and I'm not going to ask you what you think and then lose it. That one is for whoever set RichOS up to look at; it isn't yours to fix.",
    c: "NEEDS-SOMEONE-ELSE",
    fixture: "feedback-unavailable",
    why:
      "`FEEDBACK_STORE_UNAVAILABLE`. The one file would not open, which nothing in the app " +
      "can change, so it names the party who can and offers no control. The four keys are " +
      "NOT rendered beside it: asking him what he thinks and then dropping the answer is " +
      "worse than not asking, and a set of buttons that record nothing would be exactly that.",
  },
  {
    s: "What's on this machine",
    c: "INFORMATIONAL",
    fixture: "feedback",
    why:
      "The history section's heading, and a deliberate statement of scope rather than a " +
      "neutral label — 'this machine' is the whole of where an answer goes in this version.",
  },
  {
    s: "Nothing is recorded here yet. RichOS never puts the question to you on its own. This panel is the only place it is asked.",
    c: "INFORMATIONAL",
    fixture: "feedback",
    why:
      "A readable store holding nothing — and it renders ONLY when the read succeeded, " +
      "which is why it is a different element from the store-would-not-open state. The " +
      "second sentence exists because an empty history could otherwise read as 'you had " +
      "nothing to say'; the truthful reason is that nothing has ever asked him, and this " +
      "build deliberately never will (`feedback.rs`: all five moments in the reference case " +
      "were volunteered mid-work, none at session end).",
  },
  {
    s: "What kind of failure was it?",
    c: "CONTROL",
    fixture: "feedback-choosing",
    why: "The accessible name of the failure-class radio group — a `<legend>` over its own controls.",
  },
  {
    s: "How many times this session?",
    c: "CONTROL",
    fixture: "feedback-choosing",
    why: "The accessible name of the occurrence radio group. Closed, never an integer field.",
  },
  {
    s: "What went wrong",
    c: "CONTROL",
    fixture: "feedback-choosing",
    why: "The accessible name of the diagnosis checkbox group — the terms that compose the report.",
  },
  {
    s: "What let it happen",
    c: "CONTROL",
    fixture: "feedback-choosing",
    why: "The accessible name of the contributing-condition group. Optional, and omitted from the report entirely when empty.",
  },
  {
    s: "Show me exactly what you'd say",
    c: "CONTROL",
    fixture: "feedback-choosing",
    why:
      "#feedback-show-preview. Disabled until the selection can actually be assembled, " +
      "because a control that appears and then refuses teaches him the surface is unreliable.",
  },
  {
    s: "Yes, report that",
    c: "CONTROL",
    fixture: "feedback-previewing",
    why: "#feedback-approve — and it is only reachable after the report has been rendered and read.",
  },
  {
    s: "No, don't report that",
    c: "CONTROL",
    fixture: "feedback-previewing",
    why: "#feedback-refuse. A declined report is not a report: the payload is dropped and nothing about it is recorded.",
  },
  {
    s: "Taken down. It stays on this machine.",
    c: "INFORMATIONAL",
    fixture: "feedback-rated",
    why: "A rating recorded with no offer made — a `3`, or a dismissal. States where it went, and promises nothing else.",
  },
  {
    s: "Taken down, with no report attached.",
    c: "INFORMATIONAL",
    fixture: "feedback-declined-report",
    why: "He was offered the chance to report and said no. Says what was kept, which is the rating and only the rating.",
  },
  {
    s: "Taken down word for word as you read it. It stays on this machine.",
    c: "INFORMATIONAL",
    fixture: "feedback-approved",
    why:
      "An approved report. 'Word for word as you read it' is a checked claim rather than a " +
      "reassurance: `feedback_record` re-renders the selection and refuses the write if it " +
      "is not byte-identical to the block he was shown.",
  },
  {
    s: "You approved this report:",
    c: "INFORMATIONAL",
    fixture: "feedback-approved",
    why:
      "The label over a stored approval's text, which is re-rendered from the stored payload " +
      "rather than kept as a second free-text copy — the copy would have put an unvalidated " +
      "string in the durable record, which is the channel this design exists to close.",
  },
  {
    s: "You were offered a report and said no.",
    c: "INFORMATIONAL",
    fixture: "feedback-declined-report",
    why:
      "A stored `ReportDecision::Declined`. The offer having been made is part of what " +
      "happened, and a row that showed only the rating would lose it.",
  },

  // -------------------------------------------------------------------------------------
  // WHICH COMPANY THIS COPY OF RICH WORKS FOR (slice 4, 2026-09-01)
  //
  // WHAT IS NOT HERE, AND WHY. The durable SETTING for this — the row in the universal
  // settings menu — lives in `settings-button.js`, which `UI_SOURCES` does not scan
  // (`index.html`, `main.js`, `timeline.js` only). So its four strings are outside this
  // registry, exactly as Techy Mode's and the opening screen's rows in the same file
  // already are. That is a blind spot of the derivation, not an exemption granted here, and
  // it is covered instead by two named checks at the foot of `affordances.js` which drive
  // the real menu and assert the control and the pinned statement. The strings BELOW are
  // the ones the shell itself renders: the launch picker, the composer's block, and the
  // Rust refusals the shell relays verbatim.
  //
  // Every row here exists because a double-clicked bundle has working directory `/`, which
  // owns no entity, so `EntityRegistry::resolve_root` refuses to guess (ECS §3.3 — correct,
  // and unchanged). Before this pass the ONLY routes to an entity were `RICHOS_ENTITY` and
  // a working directory, and a CEO opening an app from Finder has neither. These are the
  // states of the surface that gives him one.
  // -------------------------------------------------------------------------------------
  {
    s: "Choose the company",
    c: "CONTROL",
    why: "The button beneath the composer's block (`#choose-company-btn`). It IS the affordance.",
  },
  {
    s: "Which company is this copy of Rich for?",
    c: "CONTROL",
    why:
      "Two places, one string, and it is a LABEL in both: the picker dialog's title, which " +
      "`aria-labelledby` points the listbox at, and the settings popover's heading, which " +
      "names the radiogroup below it. Neither is a state; each is the accessible name of the " +
      "control it sits above.",
  },
  {
    s: "I don't know which company this work is for yet, so I won't file it anywhere. Pick one and I'll take it from there.",
    c: "ACTIONABLE",
    control: "#choose-company-btn",
    fixture: "company-unchosen",
    why:
      "The composer's block on a launch that resolved no company — the state EVERY " +
      "double-clicked launch is in until he answers once. It is his to clear, so the control " +
      "is rendered directly beneath the sentence rather than described: the same button also " +
      "reopens the picker if he dismissed it.",
  },
  {
    s: "Send is off until I know the company",
    c: "ACTIONABLE",
    control: "#choose-company-btn",
    fixture: "company-unchosen",
    why:
      "The composer's placeholder while a company block is up — candidate-.2 defect #6. The " +
      "box used to read 'Talk to Rich…' over a field that would take his sentence and refuse " +
      "to send it, which `showUnboundView` had already named for the OTHER blocked state: " +
      "'an inviting Talk to Rich… above a dead field is the composer telling a small lie " +
      "about what it will do'. Same treatment, same reason, and the sibling row 'Send is off " +
      "for this thread' is the one this follows. " +
      "ONE STRING FOR THREE BLOCKS, and the class is the one that fits the two he can clear: " +
      "no company chosen and no company known are both his, and `#choose-company-btn` sits " +
      "directly beneath. The third — a company pinned from outside the window that cannot be " +
      "made sense of — is NEEDS-SOMEONE-ELSE, and it is `COMPANY_PINNED_BLOCK`'s own row that " +
      "carries that, rendered in the line immediately above the box and attached to the box " +
      "itself by `aria-describedby`. The placeholder says only what the box will do and names " +
      "neither a party nor an instruction, which is why it does not have to.",
  },
  {
    s: "I'll keep everything you tell me under the company you pick and I'll remember it, so you won't be asked again. You can change it later in Settings.",
    c: "ACTIONABLE",
    control: "#entity-picker-list .picker-item",
    fixture: "company-unchosen",
    why:
      "The picker's second line, shown only when the question is about this COPY of Rich " +
      "rather than about one thread. It exists because the same dialog asked the same-looking " +
      "question on every launch before this pass and remembered nothing; saying the answer is " +
      "kept is the difference between one question and a permanent one. The control is the " +
      "list of companies directly beneath it.",
  },
  // ---- ADDING A COMPANY (2026-09-04) ----------------------------------------------------
  //
  // WHY THESE ROWS EXIST. Until today the picker's rows WERE the registry, the registry was
  // a `const` table of the app author's six companies compiled into the binary, and there
  // was no door anywhere in the product for a second person to add his own. On any machine
  // but his the app offered him a choice among businesses that were not his, or a composer
  // that refused every send. Every string below is part of the door.
  {
    s: "I don't know about any of your companies yet. Tell me one and I'll start keeping its work together. You can add the rest whenever you like.",
    c: "ACTIONABLE",
    control: "#entity-add-name",
    fixture: "company-none-registered",
    why:
      "The picker's opening line on a FIRST LAUNCH, where the list is empty. It is his to " +
      "clear and the field that clears it is directly beneath, which is why this is the " +
      "line rather than a silent empty dialog — a registry-driven picker renders nothing at " +
      "all when the registry is empty, and nothing is not an answer.",
  },
  {
    s: "Not one of these? Add it here.",
    c: "ACTIONABLE",
    control: "#entity-add-name",
    fixture: "company-unchosen",
    why:
      "The same form's lead when he DOES have companies listed. Two sentences rather than " +
      "one, because 'I don't know about any of your companies' is false on an install that " +
      "has five of them, and a line that is false in one of its two states is a line nobody " +
      "reads in either.",
  },
  {
    s: "What's the company called?",
    c: "CONTROL",
    why:
      "The `<label for=\"entity-add-name\">` — the field's accessible name, not a state. It " +
      "is a question because the control is a text field and the field has nothing else to " +
      "say what belongs in it.",
  },
  {
    s: "Its folder on this Mac",
    c: "CONTROL",
    why:
      "The `<label for=\"entity-add-folder\">`. The word 'optional' is inside the same " +
      "label element, so a screen reader announces the field as optional rather than " +
      "leaving that in a hint below it.",
  },
  {
    s: "You can leave this blank.",
    c: "INFORMATIONAL",
    fixture: "company-unchosen",
    why:
      "Beside the folder field: a person who does not know his own folder path must not stop " +
      "here. It promises nothing about the folder (product hunt 2026-10-15, finding 16: the " +
      "old sentence promised the company would be picked whenever RichOS started from inside " +
      "the folder, which a Mac app opened from the Dock or Finder never does).",
  },
  {
    s: "Add this company",
    c: "CONTROL",
    why: "The button's label (`#entity-add-go`). It IS the affordance the two rows above name.",
  },
  {
    s: "I don't know about any of your companies yet, so I've nothing to file this under. Tell me one and I'll take it from there.",
    c: "ACTIONABLE",
    control: "#choose-company-btn",
    fixture: "company-none-registered",
    why:
      "The composer's block on a first launch, and a SEPARATE sentence from 'Pick one and " +
      "I'll take it from there' — because 'pick one' is not an instruction a person with an " +
      "empty list can follow. The control reopens the picker, where the form that clears it " +
      "lives.",
  },
  {
    s: "Your list of companies is saved at",
    c: "FRAGMENT",
    fixture: "company-registry-unreadable",
    why:
      "The opening of the unreadable-registry sentence, composed in `registryUnreadableLine` " +
      "around the file's own path. Classified against the whole sentence, whose row is " +
      "below; the path between the halves is a fact about one machine, not a string.",
  },
  {
    s: "and I couldn't read it just now, so I'm not showing any, rather than showing you a wrong list. That file is fixed by whoever set RichOS up.",
    c: "NEEDS-SOMEONE-ELSE",
    fixture: "company-registry-unreadable",
    why:
      "The close of the same sentence, and the state it describes is not his: a file that " +
      "will not parse is fixed by whoever set RichOS up, and it names that party. It is " +
      "NOT the empty-list sentence and must never be collapsed into it — telling him he has " +
      "not named a company, when he has and it is one typo from working, would invite him " +
      "to enter it twice. Adding a company waits for the list to be readable.",
  },
  // ---- and the Rust refusals the shell relays verbatim ---------------------------------
  {
    s: "I need a name for the company before I can file anything under it. Anything you'd recognize on a button is fine. You can change it later.",
    c: "ACTIONABLE",
    control: "#entity-add-name",
    fixture: "company-none-registered",
    why:
      "`register_entity`'s refusal of a blank name, rendered into `#entity-add-error` " +
      "beside the field that fixes it. It says what a good answer looks like rather than " +
      "only that the answer was wrong.",
  },
  {
    s: "That name doesn't have any letters or numbers in it, so I can't make a file-safe label out of it. Try a name with a word in it.",
    c: "ACTIONABLE",
    control: "#entity-add-name",
    fixture: "company-none-registered",
    why:
      "The other way a name is refused: the id is DERIVED from what he typed, and a name " +
      "with nothing in the id's character class derives nothing. Same field, same place.",
  },
  {
    s: "I already have a lot of companies with names like \"{name}\" and I couldn't make a distinct label for another one. Try a name that's a bit more specific.",
    c: "UNREACHABLE",
    why:
      "`register_entity`'s 99-collision bound. It needs ninety-nine companies whose names " +
      "all derive to one label; no fixture builds that and no person will. It exists so the " +
      "suffix loop terminates in a sentence rather than in a panic, and it is listed here " +
      "so the claim that it is unreachable is on the record rather than assumed.",
  },
  {
    s: "there's nothing at that path on this Mac",
    c: "FRAGMENT",
    why:
      "One of three reasons composed into `company_folder_message`, which wraps them in a " +
      "sentence naming the folder and the way out ('or leave it blank'). Never rendered " +
      "alone. This is the common one — a typed path that names nothing — and it is checked " +
      "rather than assumed precisely because a company registered against a folder that is " +
      "not there can never be selected by launching from it, and would surface weeks later " +
      "as 'Rich keeps asking me which company this is'.",
  },
  {
    s: "it isn't a full path from the top of the disk",
    c: "FRAGMENT",
    why:
      "The second reason in the same sentence: resolution is lexical, so a relative root " +
      "can never match anything and storing one would be a dead entry that looks live.",
  },
  {
    s: "that's a file, not a folder",
    c: "FRAGMENT",
    why: "The third reason in the same sentence, kept distinct because the fix differs.",
  },
  // ---- FIRST-RUN SETUP (Option D) — `setup.rs`, `setup_view.rs` -------------------------
  //
  // §19 states the condition these rows exist for: "today RichOS runs on his Mac and would
  // not run on anyone else's". Every machine but the CEO's opens on this sheet.
  {
    s: "There's a bit of setting up to do first.",
    c: "CONTROL",
    why:
      "The setup sheet's title, and `aria-labelledby` points the dialog at it. It is the " +
      "accessible name of the control beneath it, not a state — the same classification, " +
      "for the same reason, as the memory dialog's and the entity picker's titles. It is " +
      "replaced at open by one of the two counted titles below.",
  },
  {
    s: "There are a couple of things I need on this Mac.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-missing-both",
    why:
      "The title a customer's Mac opens on — no Claude Code and no engine directory. It is " +
      "entirely his to clear and it takes one press, so the button sits in the same dialog. " +
      "It counts in words rather than items because \"2 items\" is a package manager's " +
      "sentence and this is a conversation.",
  },
  {
    s: "There's one thing I need on this Mac.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-missing-engine",
    why:
      "The same state with one piece missing rather than two — a machine that already has " +
      "Claude Code and no engine, which is what a customer who installed Claude Code " +
      "himself is in. Same control, same press. It has its OWN fixture because the plural " +
      "title and this one cannot both render at once, and a fixture that happened to show " +
      "the other would have asserted nothing.",
  },
  {
    s: "I can get them myself. You just have to say so.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-missing-both",
    why:
      "The sheet's second line, shown only when this build can actually install what is " +
      "missing. It is the sentence that makes the press meaningful, so it is classified " +
      "with the press and not as a description — and it is deliberately absent in the " +
      "unpinned state below, where no press would help.",
  },
  {
    s: "I can get it myself. You just have to say so.",
    c: "ACTIONABLE",
    control: "#setup-go",
    fixture: "setup-missing-engine",
    why:
      "The same sentence for one missing piece rather than two. It has its own row for the " +
      "reason the two titles do: until 2026-09-04 there was only the plural, so a machine " +
      "missing only the engine read \"There's one thing I need on this Mac. I can get them " +
      "myself\" — the first screen a customer ever sees, disagreeing with itself in its own " +
      "second sentence.",
  },
  {
    s: "I couldn't finish the setup.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy:
      "the note directly beneath it — \"That's everything I could do — something is still " +
      "missing. That part is for whoever set RichOS up to look at.\" — which names the party",
    why:
      "The other ending's heading, and it carries no fixture for the same reason its note " +
      "carries none: reaching it needs a component to vanish between the install and the " +
      "backend's re-read of the disk. It does not name the party itself because the sentence " +
      "under it does, in the same view, and repeating it would make a two-line dialog say the " +
      "same thing twice.",
  },
  {
    s:
      "This copy of RichOS wasn't built with an engine to install, so I can't fetch one. It " +
      "needs whoever set RichOS up to publish one and pin it.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: "setup-unpinned",
    why:
      "A build carrying no engine pin. `setup.rs` refuses rather than fetching whatever a " +
      "URL returns, so the sheet explains and names the party — and `#setup-go` is HIDDEN, " +
      "because a button that would certainly fail is worse than no button. It ships as " +
      "`setup_view::SETUP_UNPINNED_NOTE` as well as `SetupError::EngineUnpinned`'s Display, " +
      "with a Rust test requiring the two to be one string: an `#[error(...)]` attribute is " +
      "not somewhere this scrape can see, and a sentence this registry cannot see is one " +
      "nobody has said whether the CEO can act on.",
  },
  {
    s: "Setup is done.",
    c: "INFORMATIONAL",
    fixture: "setup-finished",
    why:
      "The installation heading confirms that software setup completed. Account connection is reported separately below it.",
  },
  // ---- ROUND 19, STATES 1 TO 4 (dictation plan slice 4), drawn only once dictation is there
  // (`ask.dictation`, off until slice 5). `tests/setup.js` cases 2a and 23 to 26 render each one.
  {
    s: "Setting things up",
    c: "INFORMATIONAL",
    fixture: null,
    why: "Round 19's heading while the press runs (state 2). The rows under it say each step's state; nothing asks him to act.",
  },
  {
    s: "You're all set.",
    c: "INFORMATIONAL",
    fixture: null,
    why: "Round 19's heading once Claude Code, the engine and the voice and video tools are all in (state 3). Start, beside it, is the way on.",
  },
  {
    s: "Voice is ready. You can just talk to me now instead of typing.",
    c: "INFORMATIONAL",
    fixture: null,
    why: "Rich's line on the finished sheet (state 3): voice works now. It names no control; the talk button beside the message box is the offer's subject, and Start closes the sheet.",
  },
  {
    s:
      "Sit tight, we need to download about 1 GB of local voice AI so that you can just talk to Rich instead of typing. " +
      "This will save you $140+/year👍 because you won't need Wispr Flow with this setup.",
    c: "INFORMATIONAL",
    fixture: null,
    why:
      "His download line, word for word (`setup_view::SETUP_DOWNLOAD_LINE`), shown as Rich's line only while both speech models are " +
      "fetched. It says what is happening and why; the download needs nothing from him.",
  },
  // ROUND 117.2 (`suite-tools.js`): the eight tools that come
  // with Rich. The setup sheet's strip, the tools card under Rich's note and the line above the
  // message box.
  {s: "Eight tools come with me, free.", c: "INFORMATIONAL", why: "Round 117.2: the heading of the setup sheet's strip of eight tools. Pointing at an icon says what that tool does; nothing is asked of him."},
  {s: "Talk instead of typing, anywhere on this Mac. A free & private/local replacement for Wispr Flow. It saves you $140+/year👍", c: "INFORMATIONAL", why: "Round 70: RichScribe's line under the setup sheet's strip, the CEO's words. What it is; Set it up is the sheet's next step."},
  {s: "Automatic meeting notes whenever you want. A free & private Granola Business replacement that saves you $160+/year👍", c: "INFORMATIONAL", why: "Round 70: RichBrief's line under the setup sheet's strip, the CEO's words."},
  {s: "Instantly find everything. Even if you don't remember anything. Just describe what you want and RichFinder will find it!", c: "INFORMATIONAL", why: "Round 70: RichFinder's line under the setup sheet's strip, the CEO's words. It says how the tool works once it is in use; nothing is asked of him on the sheet."},
  {s: "Never organize another screenshot or file again. Just click it, hit your RichScribe key, say a few words and you're done!", c: "INFORMATIONAL", why: "Round 70: RichCleaner's line under the setup sheet's strip, the CEO's words. How the tool works once it is in use; nothing is asked of him on the sheet."},
  {s: "The best free & open-source file manager for Mac. You'll never want to use Apple's Finder for the rest of your LIFE!", c: "INFORMATIONAL", why: "Round 70: RichFiles' line under the setup sheet's strip, the CEO's words."},
  {
    s: "One more thing: eight tools came with me. Six are already working, but RichScribe (which also powers RichCleaner) wants your OK.",
    c: "ACTIONABLE",
    control: "#suite-turn-on",
    fixture: null,
    why: "Round 70, step 7: Rich's note after he says he is reading up, the CEO's words. The OK it asks for is Turn on RichScribe, in the card under it.",
  },
  {
    s: "One more thing, then I'm out of your way: eight tools came with me. Six are already working, but RichScribe (which also powers RichCleaner) wants your OK.",
    c: "ACTIONABLE",
    control: "#suite-turn-on",
    fixture: null,
    why: "Round 70, step 10: the same note after Not now to onboarding, the CEO's words. Turn on RichScribe is in the card under it.",
  },
  {s: "Turn on RichScribe", c: "CONTROL", why: "Round 70: the tools card's first answer. It opens the card's turn-on: the key, the microphone and Accessibility, each asked when he presses it."},
  {s: "Talk instead of typing, in any app on this Mac. A free & private/local replacement for Wispr Flow (saves you $140+/year).", c: "INFORMATIONAL", why: "Round 70: RichScribe's line at the head of the tools card. Turn on RichScribe is beside it."},
  {s: "Which key starts it?", c: "ACTIONABLE", control: ".suite-key", fixture: null, why: "Round 70: the tools card's key question, over the twelve function keys that answer it."},
  {
    s: "Tap once to start, once more to stop. Nothing to hold down. Any function key works.",
    c: "ACTIONABLE",
    control: ".suite-key",
    fixture: null,
    why: "Round 70: how the key is used, under the function keys in the tools card. Choosing one of them is the action it speaks to.",
  },
  {s: "So I can hear you, only while you dictate.", c: "ACTIONABLE", control: "#suite-allow-microphone", fixture: null, why: "Round 70: why RichScribe asks for the microphone, the sheet's words, beside its Allow in the tools card."},
  {s: "So I can type your words where your cursor is, in any app.", c: "ACTIONABLE", control: "#suite-allow-accessibility", fixture: null, why: "Round 70: why RichScribe asks for Accessibility, the sheet's words, beside its Allow in the tools card."},
  {s: "macOS is asking you", c: "INFORMATIONAL", why: "Round 70: a permission row of the tools card while macOS's own question is up. macOS's question is the control, and it is in front."},
  {s: "Open System Settings", c: "CONTROL", why: "Round 70: a refused permission's row in the tools card opens its pane in System Settings, as the RichScribe sheet's does."},
  {s: "RichScribe is on. Click into any app, press", c: "FRAGMENT", why: "Round 70: the tools card's line once RichScribe works, up to the key's cap; Try it here is beside it."},
  {s: "and talk. Your voice is transcribed on this Mac.", c: "FRAGMENT", why: "Round 70: the same line after the key's cap."},
  {s: "When a call starts, press a button. And when it ends, you'll have the notes & more.", c: "INFORMATIONAL", why: "RichBrief's description in the tools card."},
  {s: "Instantly find everything. Even if you don't remember anything.", c: "INFORMATIONAL", why: "RichFinder's description in the tools card."},
  {s: "Auto-cleans your desktop! Never organize another screenshot again.", c: "INFORMATIONAL", why: "RichCleaner's description in the tools card."},
  {s: "The best free & open-source file manager for Mac.", c: "INFORMATIONAL", why: "RichFiles' description in the tools card."},
  {s: "A better screenshot tool and a super-fast image viewer.", c: "INFORMATIONAL", why: "RichGlance's description in the tools card."},
  {s: "What if you could have a 10 times better desktop experience?", c: "INFORMATIONAL", why: "RichDesktop's description in the tools card."},
  {s: "Unbreakable passwords from scratch without saving any.", c: "INFORMATIONAL", why: "RichPass' description in the tools card."},
  {s: "What if you could have a 10x better desktop UX? Would you want to make your life easier and more fun?", c: "INFORMATIONAL", why: "RichDesktop's description on hover or focus in the setup strip."},
  {s: "The best free & open-source screenshot tool for Mac. Everything you've been missing from Apple's standard screenshot tool.", c: "INFORMATIONAL", why: "RichGlance's description on hover or focus in the setup strip."},
  {s: "Safer than any password manager. A smart and secure way to re-generate unbreakable passwords from scratch without saving any.", c: "INFORMATIONAL", why: "RichPass' description on hover or focus in the setup strip."},
  {s: "RichGlance lives here", c: "INFORMATIONAL", why: "The rail label while pointing at RichGlance's tile."},
  {s: "RichDesktop lives here", c: "INFORMATIONAL", why: "Where the RichDesktop tile says it lives. The rail callout adds its shortcut."},
  {s: "RichPass lives here", c: "INFORMATIONAL", why: "The rail label while pointing at RichPass' tile."},
  {s: "Comes to you when a call starts", c: "NOT-RENDERED", why: "Round 70: RichBrief's where, read only as part of its tile's accessible name; RichBrief shows its prompt preview instead of a rail label."},
  {s: "RichFinder lives here", c: "INFORMATIONAL", why: "Where the RichFinder tile says it lives. The rail callout adds its shortcut."},
  {s: "RichCleaner lives here", c: "INFORMATIONAL", why: "Round 70: the label beside RichCleaner's rail item while its tile is pointed at."},
  {s: "RichFiles lives here", c: "INFORMATIONAL", why: "Round 70: the label beside RichFiles' rail item while its tile is pointed at."},
  {s: "RichBrief · what you will see", c: "INFORMATIONAL", why: "Round 70: the head of RichBrief's prompt preview, shown while its tile is pointed at. A picture of the prompt; it takes no clicks."},
  {s: "Call detected in {app}.", c: "INFORMATIONAL", why: "Identifies the application when a recent meeting title is unavailable. The existing prompt supplies the recording choices."},
  {s: "Call detected in Zoom.", c: "INFORMATIONAL", why: "Round 70: the preview's title, the meeting panel's own words for a detected call (meeting-panel.js). A picture; it takes no clicks."},
  {s: "Or just say it: press", c: "FRAGMENT", why: "Round 70, step 8: the line above the message box when Rich comes back with his questions and RichScribe works, up to the key's cap; Talk now ends it."},
  {s: "your RichScribe key", c: "FRAGMENT", why: "Round 70: the key's name in 'Press <key> and talk.' when RichScribe's state has not been read yet; said when Try it here or Talk now could not start the bar."},
  {
    s: "{FILE_NAME} is not a JSON object",
    c: "NOT-RENDERED",
    why: "`dictation_offer.rs`: why the offer was not made, printed to the log; the window shows no offer and no sentence.",
  },
  {
    s: "{FILE_NAME} is not readable: {e}",
    c: "NOT-RENDERED",
    why: "`dictation_offer.rs`: why the offer was not made or not recorded, printed to the log; never on screen.",
  },
  {
    s: "{FILE_NAME} could not be read: {e}",
    c: "NOT-RENDERED",
    why:
      "Two sources, one string, never on screen from either. (1) `dictation_offer.rs:48`, for a " +
      "dictation.json that could not be opened: `view` prints it to the log (`dictation_offer.rs:67`) " +
      "and shows no offer; `mark_shown` returns it from `dictation_offer_shown` (main.rs), which " +
      "logs it and whose only caller, `invokeQuiet` (ui/main.js), discards the error. (2) " +
      "`dictation/store.rs:61`, dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md " +
      "rev 2): the dictation tool is the same executable started with `--richos-dictation` " +
      "(dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no " +
      "command; slice 1 has no screens (dictation/mod.rs). In the tool it is written to dictation.log " +
      "(`log::line`, tool.rs:128 and :320); in the app `dictation_app` prints it with " +
      "`eprintln!(\"[richos] dictation: {why}\")` (dictation_app.rs:200). Neither returns it to the webview.",
  },
  {
    s: "That's everything I could do. Something is still missing. That part is for whoever set RichOS up to look at.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    why:
      "The other ending, and the reason `run_setup` re-reads the disk instead of trusting " +
      "that no step threw: a run whose steps all returned Ok while something is still " +
      "absent must not say \"I'm ready\". It names the party because the fact of WHICH piece " +
      "is missing is on the operator's boot line and not on his screen. Reaching it needs a " +
      "component to vanish between the install and the re-read, so it is classified here " +
      "rather than fixtured — an unreachable-from-the-mock state that is still shipped is " +
      "exactly the kind this registry exists to keep honest.",
  },
  {
    s: "Your memory folder.",
    c: "CONTROL",
    why:
      "The same dialog's heading AFTER he has answered it, and it exists because the question " +
      "used to stay on screen above its own answer: \"Where should I keep what you tell me?\" " +
      "over \"That's set up.\" — and, on a machine with no compiler, over the sentence saying " +
      "the folder cannot be read yet. It is the accessible name of the dialog it labels, not a " +
      "state, which is the same classification the question below carries.",
  },
  {
    s: "Where should I keep what you tell me?",
    c: "CONTROL",
    why:
      "The first-run memory dialog's title, and `aria-labelledby` points the dialog at it. " +
      "It is the accessible name of the control beneath it, not a state — the same " +
      "classification, for the same reason, as the entity picker's title.",
  },
  {
    s:
      "I'll keep your decisions, your companies and how you work in a folder on this Mac and " +
      "nothing in it leaves this Mac. If this looks right, I'll set it up now.",
    c: "ACTIONABLE",
    control: "#memory-setup-go",
    fixture: "memory-unprovisioned",
    why:
      "The state a fresh install is in: no corpus anywhere, which is what the installed " +
      "bundle measurably reported the moment its hand-made pointer was removed. It is " +
      "entirely his to clear and it takes one click, so the button sits directly beneath " +
      "the sentence and the location it will use is SHOWN above it — his part is a choice, " +
      "never a path he types. Nothing behind the button picks a location when he has not: " +
      "`provision` refuses an unset target by name.",
  },
  {
    s:
      "That's set up. From now on I'll keep what you tell me in that folder and read it back " +
      "when it matters.",
    c: "INFORMATIONAL",
    why:
      "What he sees after answering, when the corpus resolved AND the compiler is installed. " +
      "Nothing to do — it is the confirmation that the question is over, and it carries no " +
      "imperative aimed at him.",
  },
  {
    s:
      "Your memory folder is on this Mac and I can't read or write it yet: the part of me that " +
      "does isn't in this version. Nothing else is affected: our conversations stay on this Mac " +
      "and I pick them up when you come back. There's nothing for you to install and nothing for " +
      "you to fix. I'll start using the folder on my own as soon as that part arrives.",
    c: "INFORMATIONAL",
    fixture: "memory-no-compiler",
    why:
      "Two moments, one sentence: a boot that resolves a corpus and no compiler, and a setup " +
      "that finishes the same way. " +
      "IT WAS NEEDS-SOMEONE-ELSE UNTIL 2026-09-04 AND THE PARTY WAS THE DEFECT. The sentence " +
      "read \"It needs whoever set RichOS up to add it\", which is the right shape on a machine " +
      "somebody else set up and a dead end on a customer's: Andreas installs RichOS himself, so " +
      "the party is HIM, and the product's headline promise ended on an instruction to fetch a " +
      "third party who does not exist. That is the same argument the Anthropic-account row above " +
      "makes for its own bucket — when the person is him, NEEDS-SOMEONE-ELSE is the wrong " +
      "answer, because that bucket exists to point him at somebody who is not him. " +
      "HERE THERE IS NOBODY AT ALL, WHICH IS WHY IT IS INFORMATIONAL AND NOT ACTIONABLE. The " +
      "missing piece is the loro compiler, and it has no route onto any machine: the public " +
      "product repo tracks no `loro/` file, the signed bundle's Resources hold `icon.icns` and " +
      "nothing else, and the engine release asset carries `engine/`, which holds no compiler. " +
      "Neither he nor an operator can install what ships from nowhere, so no control is drawn " +
      "and no party is named — the sentence states what does not work, what still does, and " +
      "that nothing is required of him. It issues no instruction to him, which is the property " +
      "the INFORMATIONAL bucket owes.",
  },
  {
    s: "This copy of me was told which company it works for when it was started up, from outside this window and I can't make sense of what it was told, so I won't file anything until whoever set RichOS up has sorted it out.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: "company-pinned-unresolved",
    why:
      "`RICHOS_ENTITY` set to something this build does not have. The variable short-circuits " +
      "resolution BEFORE the saved choice, so no picker is opened — every answer he could give " +
      "would be written to disk and then never read, and asking a question whose answer is " +
      "guaranteed to be swallowed is worse than saying who owns the fix.",
  },
  {
    s: "This copy of me was told which company it works for when it was started up, from outside this window, so I can't move it from in here. Whoever set RichOS up is the one who changes that.",
    c: "UNREACHABLE",
    why:
      "`ENTITY_PINNED_MESSAGE` — `choose_entity`'s refusal when `RICHOS_ENTITY` is set. No " +
      "path in the shipped UI reaches it, and that is checkable rather than asserted: the two " +
      "callers of `choose_entity` are the picker's rows and the settings radios, and " +
      "`buildCompanyRow` (settings-button.js) draws a statement and no control while " +
      "`pinnedByEnvironment` is true, and `requireCompanyChoice` returns before opening the " +
      "picker in the same condition. It is " +
      "the guard for a caller that is not this UI. If it ever renders, the bug is ours.",
  },
  {
    s: "first-run setup is incomplete",
    c: "NOT-RENDERED",
    why:
      "`send_message` could not attach a lease AND `setup_view::detect` found something missing on disk. The CEO gets `SETUP_INCOMPLETE_*` instead; this is the operator half. " +
      "It is the `why` argument to `main.rs::refused_send`, which prints it with " +
      "`eprintln!` and returns the CEO sentence UNCHANGED — the nightly's D4, where a " +
      "typed message that never became a turn reached the window and said nothing to the " +
      "log. This scrape sees it because it sits beside `Err(` in the command layer, " +
      "which is the one shape `RUST_CEO_CONTEXT` cannot tell apart from CEO copy.",
  },
  {
    s: "no compute lease and no factory",
    c: "NOT-RENDERED",
    why:
      "The same refusal with nothing missing on disk, so the cause is the account rather than the install. The CEO gets `LEASE_UNAVAILABLE_MESSAGE`. " +
      "It is the `why` argument to `main.rs::refused_send`, which prints it with " +
      "`eprintln!` and returns the CEO sentence UNCHANGED — the nightly's D4, where a " +
      "typed message that never became a turn reached the window and said nothing to the " +
      "log. This scrape sees it because it sits beside `Err(` in the command layer, " +
      "which is the one shape `RUST_CEO_CONTEXT` cannot tell apart from CEO copy.",
  },
  {
    s: "no active thread",
    c: "NOT-RENDERED",
    why:
      "No thread is open to file the message under. The CEO gets the open-a-conversation line. " +
      "It is the `why` argument to `main.rs::refused_send`, which prints it with " +
      "`eprintln!` and returns the CEO sentence UNCHANGED — the nightly's D4, where a " +
      "typed message that never became a turn reached the window and said nothing to the " +
      "log. This scrape sees it because it sits beside `Err(` in the command layer, " +
      "which is the one shape `RUST_CEO_CONTEXT` cannot tell apart from CEO copy.",
  },
  // GONE, 2026-09-17, and the deletion is the point rather than the tidying: "the active
  // thread changed between render and send" and its CEO sentence, "The conversation changed
  // before your message was sent. Open the original conversation to try again.", were the
  // refusal `send_message` gave when the named conversation was not the single active one.
  // The CEO's Two Riches page is "any number of conversation threads" and "the CEO could
  // open and run multiple things in parallel"; a message to any conversation is now
  // answered on that conversation, so there is no state here to classify. Two states
  // removed from the product is two rows removed from this file — the suite requires it in
  // both directions, and it is what failed when the rows outlived the strings.
  {
    s: "entity not resolved from {}: {e}",
    c: "NOT-RENDERED",
    why:
      "A note from `resolve_boot_entity`, printed by `boot_entity` with `eprintln!` and never " +
      "returned to the webview. It is a `format!` rather than an `eprintln!` for one reason: " +
      "the resolver is a pure function of its arguments so the ORDER of the four steps can be " +
      "asserted by a test, which the version it replaced — reading `std::env::var` and " +
      "`current_dir()` inline — structurally could not be. Its audience is a terminal.",
  },

  // -------------------------------------------------------------------------------------
  // UNREACHABLE / NOT-RENDERED
  // -------------------------------------------------------------------------------------
  {
    s: "I can't tell which company this work belongs to, so I won't guess. Filing it under the wrong one would mix two companies' records together and that's not a mistake worth risking to save you a question. Pick the company and I'll keep everything under it from then on.",
    c: "ACTIONABLE",
    control: "#choose-company-btn",
    fixture: "corrections-read-failed",
    why:
      "IT CHANGED BUCKET ON 2026-09-01, and the bucket is the whole point of the change. " +
      "`loro_pending_corrections` resolves the entity BEFORE it touches the desk, so on a " +
      "launch with no company chosen `loro_available` is still true and the pending read " +
      "refuses with this sentence, verbatim, in the desk's `readFailed` branch. It used to " +
      "be NEEDS-SOMEONE-ELSE and it named its party, because picking a company genuinely " +
      "was not something the app could do — `RICHOS_ENTITY` or a working directory were " +
      "the only two routes and a CEO has neither. Slice 4 gave him both a launch picker " +
      "and a preferences row, so the party clause was retired as a lie and this is now HIS " +
      "to fix. " +
      "THE COST, stated where a reviewer sees it: the control is `#choose-company-btn` on " +
      "the composer, and while the corrections desk is open it sits BEHIND that modal — " +
      "the desk carries its own close button (`#corrections-close`) and the same choice is " +
      "in the preferences popover, so it is one dismissal away rather than nowhere, but " +
      "this suite does not check occlusion and it would be dishonest to let the row imply " +
      "otherwise.",
  },
  {
    s: 'unknown theme {theme:?}: expected "dark", "light" or "system"',
    c: "UNREACHABLE",
    why:
      "`set_theme`'s refusal (src-tauri/src/main.rs). No path in the shipped UI reaches it: " +
      "the only caller is `RichSettings`'s theme segment, whose three buttons carry " +
      "`data-th=\"light\" | \"system\" | \"dark\"` and nothing else, and `RichTheme.setTheme` " +
      "validates again before the write. It exists because the alternative — coercing an " +
      "unexpected string to the default — would look exactly like the CEO changing his own " +
      "mind about his own machine, silently. It is the guard for a caller that is not this " +
      "UI, and it carries no control because there is nothing for him to press: if it ever " +
      "renders, the bug is ours.",
  },
  {
    s: "That isn't one of the four answers, so I haven't written anything down.",
    c: "UNREACHABLE",
    why:
      "`FEEDBACK_KEY_NOT_ONE_OF_FOUR` — `PromptOutcome::from_key`'s `None`, said out loud. " +
      "No path in the shipped UI reaches it: the only callers of `feedback_preview` and " +
      "`feedback_record` are the four buttons `renderFeedbackKeys` builds from " +
      "`feedback_wording.ratings` plus its `dismiss`, and each carries its own key. It is " +
      "the guard for a caller that is not this file, and `feedback.js` check 7b invokes the " +
      "command directly to prove it refuses rather than inventing a dismissal.",
  },
  {
    s: "I won't record that. What you were shown isn't what I would say now, so approving it would be approving something you haven't read. Ask me to show it again.",
    c: "UNREACHABLE",
    why:
      "`FEEDBACK_PREVIEW_MISMATCH`. In-process, 'he saw exactly this' is structural — " +
      "`ApprovedReport` has no public constructor and the only route to one is " +
      "`Disclosure::approve`, which cannot exist without having rendered its text. That does " +
      "not survive an IPC boundary, so the command re-renders and compares. `main.js` holds " +
      "the rendered block verbatim in `feedback.shown` and posts it back unmodified, so no " +
      "path in the shipped UI produces a mismatch; `feedback.js` check 7 invokes the command " +
      "with altered text to prove the guard is real rather than decorative.",
  },
  {
    s: "I couldn't read that audio file.",
    c: "UNREACHABLE",
    why: "CaptureError::WavRead comes only from the file-input path, which no Tauri command exposes.",
  },
  {
    s: "unknown attention tier: {tier}",
    c: "UNREACHABLE",
    why: "raise_proactive_message's Err. Registered, never invoked by main.js.",
  },
  {
    s: "no correction {key} is awaiting an answer",
    c: "INFORMATIONAL",
    why:
      "`spoken_confirm_correction`'s refusal when the key names no pending candidate. It DOES " +
      "reach the DOM now — the desk relays every rejection verbatim into #corrections-notice — " +
      "but only from a card that is already stale, and the desk re-reads both families after " +
      "every answer, so the row it names is gone by the time the sentence is on screen. " +
      "Nothing to press, and the `{key}` hole means it never renders in this literal form.",
  },
  {
    s: "nothing to add",
    c: "NOT-RENDERED",
    why:
      "`steer_message`'s empty-text refusal. Two independent reasons it never reaches the DOM: " +
      "`send()` returns at main.js:1097 before any invoke when the trimmed text is empty, and " +
      "`steer()`'s catch (main.js:1212-1219) replaces whatever the backend said with its own " +
      "authored notice about the words being back in the box.",
  },
  {
    s: "unexpected intake record: {other:?}",
    c: "NOT-RENDERED",
    why:
      "A `{other:?}` Debug hole in `steer_message` — machinery for an engineer, and unreachable " +
      "besides: `TurnControl::steer` (steering.rs:470-475) constructs `IntakeRecord::Steer` and " +
      "returns nothing else. `steer()`'s catch would swallow it either way.",
  },
  {
    s: "mock: no such command",
    c: "NOT-RENDERED",
    why:
      "A comparison string (`msg.startsWith(...)` at main.js:1057), never written to the DOM. " +
      "A genuine false positive of the prose filter, kept visible rather than special-cased " +
      "away — a filter with a hidden exception list is the next drift.",
  },

  // -------------------------------------------------------------------------------------
  // TECHY MODE (open-items row 3.1, techy-mode design §3.1/§3.3/§3.4)
  //
  // The four state sentences answer ONE question — "why is there no machinery here?" — and
  // they are deliberately four different answers. Two are INFORMATIONAL (there is genuinely
  // nothing to do about a record that was never written) and two are NEEDS-SOMEONE-ELSE (a
  // store the OS is refusing has an owner, and it is not the CEO). Collapsing them into one
  // bucket would be the same mistake as collapsing them into one sentence.
  // -------------------------------------------------------------------------------------
  {
    s: "I can't read the technical record for this conversation. It's on this machine and I haven't lost it. Something is refusing to open it and whoever set RichOS up needs to look.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    fixture: "techy-unreadable",
    why:
      "`machinery_view.rs::UNREADABLE`. Nothing to press: the CEO cannot chmod a directory " +
      "from a conversation, and offering him a Retry over a permission bit would be a " +
      "control that does nothing. It names the owner instead, and says plainly that the " +
      "record is not lost — the state it must never be confused with is `nothing_recorded`, " +
      "which claims the opposite.",
  },
  {
    s: "I can't read the stored output for this one. It's on this machine and I haven't lost it. Whoever set RichOS up needs to look.",
    c: "NEEDS-SOMEONE-ELSE",
    party: true,
    why:
      "`main.rs::RAW_UNREADABLE`, the same fault one level down — the Tier-B raw shard for " +
      "ONE record. No fixture: reaching it needs the raw sibling to be unreadable while the " +
      "Tier-A shard is fine, which is a real filesystem state and not one this harness can " +
      "produce, because `breakMachinery` takes the whole thread directory (and then there " +
      "are no rows left to expand). Named rather than left unclassified.",
  },
  {
    s: "Not part of any one exchange: this is what the session said with no turn running.",
    c: "INFORMATIONAL",
    fixture: "techy-on",
    why:
      "`index.html`'s `#between-turns-lede` — the lede over §1.5's between-turn lane. It " +
      "exists because a section of rows placed OUTSIDE the conversation invites the " +
      "question 'why are these not up there with everything else', and the answer is a " +
      "fact about the records: they carry no turn (`turnId: None`, §1.4 G4), so they have " +
      "no position in the conversation to be drawn at. Nothing for the CEO to do — it " +
      "explains a layout, it does not ask for a decision.",
  },
  {
    s: "Nothing was recorded between turns in this conversation. Rich started keeping this on 2026-08-30, so in an older conversation that is a gap in the record, not proof the session was quiet.",
    c: "INFORMATIONAL",
    // `techy-empty`, not `techy-on`: the `acme` thread that `techy-on` opens HAS
    // between-turn traffic, so the sentence correctly does not render there. The fixture
    // that shows it is the conversation with nothing recorded at all — which is also the
    // commonest way a CEO will meet it, since every thread older than 2026-08-30 is one.
    fixture: "techy-empty",
    why:
      "`machinery_view.rs::BETWEEN_TURNS_QUIET`. The honest empty state for the lane, and " +
      "shaped like `NOTHING_RECORDED` for the same reason: the lane is empty in two " +
      "different situations and only one of them means the session was quiet. Nothing to " +
      "act on — between-turn retention began on 2026-08-30 and what was never written down " +
      "is unrecoverable, exactly as it is one level up.",
  },
  {
    s: "No machinery was recorded for this conversation. Retention started on 2026-08-28. Anything Rich did before that was never written down, so this is a gap in the record, not a quiet conversation.",
    c: "INFORMATIONAL",
    fixture: "techy-empty",
    why:
      "`machinery_view.rs::NOTHING_RECORDED`. THE honest empty state, and there is nothing " +
      "to do about it by construction: routing began at richos `48561e4` and dropped bytes " +
      "are unrecoverable, forever. The second clause exists because the sentence would " +
      "otherwise read as a claim about the CONVERSATION rather than about the RECORD.",
  },
  {
    s: "Nothing has been recorded on this machine yet. The technical view reads a store that hasn't been written to. It fills up as Rich works.",
    c: "INFORMATIONAL",
    why:
      "`machinery_view.rs::NOT_RETAINED` — a fact about the INSTALL, not the thread: no " +
      "machinery root at all, or a spine with no journal attached. No fixture: the mock " +
      "always has a journal, and faking the state would prove the mock. Nothing to do — " +
      "retention is unconditional (§3.2) and starts the first time Rich uses a tool.",
  },
  {
    s: "The full output isn't kept this long. What's above is the whole record that was.",
    c: "INFORMATIONAL",
    fixture: "techy-on",
    why:
      "`main.rs::RAW_NOT_RETAINED`. §2.4's honest degrade: the Tier-B window passed over " +
      "this row and the normalized record above it is untouched. Nothing to do, and it " +
      "deliberately names NO duration — how long raw payloads survive is §7.2, the CEO's " +
      "open question, and a sentence saying '14 days' would answer it in copy.",
  },
  {
    s: "This output was longer than RichOS keeps; you're seeing the start of it.",
    c: "INFORMATIONAL",
    fixture: "techy-on",
    why:
      "`main.rs::RAW_TRUNCATED` — §2.4's 32 KB per-record cap fired and what is on screen " +
      "is a prefix. Nothing to do; the label exists because a prefix that looks whole is " +
      "worse than one that says it is not.",
  },
  {
    s: "The stored output isn't reachable in this build.",
    c: "INFORMATIONAL",
    why:
      "main.js's fallback when `get_machinery_raw` is not a registered command — the mock " +
      "harness, or a shell built without the techy commands. It states the limit rather " +
      "than leaving an empty pane, and there is nothing for the CEO to do about which " +
      "commands his build registered.",
  },
  {
    s: "Technical view · this conversation",
    c: "CONTROL",
    why: "#techy-chip's label when a per-thread pin is holding it on. Pressing it turns it off.",
  },
  {
    s: "Technical view · everywhere",
    c: "CONTROL",
    why: "#techy-chip's label when the global default is holding it on. Same button, different cause.",
  },
  {
    s: "Technical view · this company",
    c: "CONTROL",
    why:
      "#techy-chip's label when a COMPANY pin is holding it on — §7.1's middle tier, added " +
      "on the CEO's answer of 2026-09-18. Third cause, same button. The chip names the tier " +
      "rather than the company, because the scope crumb beside it already names the company " +
      "and two places printing one name is two places that can disagree.",
  },
  {
    s: "Technical view is on for every conversation in this company. Open its switch in Settings.",
    c: "CONTROL",
    why: "#techy-chip's accessible name in the company case, matching the two beside it. Since round 27 the chip opens Settings on the technical view's one switch.",
  },
  {
    s: "Technical view is on for this conversation. Open its switch in Settings.",
    c: "CONTROL",
    why: "#techy-chip's accessible name in the pinned case — the label plus what pressing it does (round 27: it opens Settings on the switch).",
  },
  {
    s: "Technical view is on for every conversation. Open its switch in Settings.",
    c: "CONTROL",
    why: "#techy-chip's accessible name in the global case. Since round 27 pressing it opens Settings on the technical view's one switch.",
  },
  // THE RAIL'S TECHY GROUP HAS NO ROW HERE ANY MORE, and that is this gate working rather
  // than a gap. Its title was "Show the technical view" and its label "In every
  // conversation"; on 2026-09-18 they became "Technical view" and "Show it" — the
  // subject/act split the Opening screen group below already uses — because a label naming
  // one scope is true of exactly one of the CEO's three choices now that the switch asks
  // which. Both new strings fall under `state-strings.js`'s documented prose floor (12
  // characters AND 3 words), so the scraper does not see them, and the staleness half of
  // the classification check refused the rows the moment they were written: a registry may
  // not claim coverage of a string nothing tracks. Where the switch applies is said in
  // #techy-hint, which IS above the floor and IS classified, three tiers' worth.
  {
    s: "On for this conversation. asks where to change it.",
    c: "CONTROL",
    why:
      "#techy-hint under the Settings switch, with the `${key}` shortcut hole folded out by " +
      "the scraper — it renders as 'On for this conversation. ⌘⇧T asks where to change it.' " +
      "It names WHICH of the three tiers is holding this conversation on, which the switch's " +
      "label carried until 2026-09-18 and can no longer carry, and it describes the KEYBOARD " +
      "affordance beside it. A control's description rather than a state: there is no fault " +
      "here and nothing has gone wrong.",
  },
  {
    s: "On for all conversations in this company. asks where to change it.",
    c: "CONTROL",
    why: "The same hint over §7.1's middle tier — a company pin is holding this one on.",
  },
  {
    s: "On for all conversations in all companies. asks where to change it.",
    c: "CONTROL",
    why: "The same hint over the global tier. Three tiers, three sentences, one hint.",
  },
  {
    s: "asks where to show it.",
    c: "CONTROL",
    why:
      "The OFF branch of #techy-hint: with the technical view off there is no tier to name, " +
      "so the hint is the shortcut, and what the shortcut DOES is ask. All four branches " +
      "promised one conversation ('shows it for one conversation only', 'changes just this " +
      "one') until 2026-09-18, when ⌘⇧T stopped being the entrance that answered the CEO's " +
      "question on his behalf — and that promise had been the whole argument for the " +
      "exception.",
  },

  // ---- §7.1'S THREE-WAY SCOPE SHEET (the CEO's answer, 2026-09-18) ---------------------
  //
  // Every string here is CONTROL and none of them is a state: the sheet is a question the
  // CEO opened by touching a switch, its three answers are radio buttons in front of him,
  // and both ways out (Cancel, Escape) are one keystroke away. Nothing has gone wrong and
  // there is nothing for him to fix — which is the distinction this registry exists to
  // make, and the reason a question's own words are not an ACTIONABLE state.
  {
    s: "Turn on the technical view",
    c: "CONTROL",
    why:
      "#techy-scope-title on the switch-ON path, and the sheet's own accessible name. It " +
      "says which direction the confirm goes, so that is never inferred from which switch " +
      "was touched. Also the markup's shipped default, which is why it is scraped from " +
      "index.html as well as from main.js.",
  },
  {
    s: "Turn off the technical view",
    c: "CONTROL",
    why: "The same title on the switch-OFF path — his 'switch it off for a given company or a given thread'.",
  },
  {
    s: "For all conversations in all companies",
    c: "CONTROL",
    why:
      "His first radio, preselected, in his own words with 'threads' -> 'conversations' — " +
      "the word every other surface in this product says to him.",
  },
  {
    s: "For all conversations in this company",
    c: "CONTROL",
    why:
      "His second radio. Hidden, not disabled, for a conversation with no company binding: " +
      "`ConfigStore::apply_techy_scope` refuses a company scope without one, and offering a " +
      "choice the store will reject is worse than offering two.",
  },
  { s: "For this conversation only", c: "CONTROL", why: "His third radio — the scope ⌘⇧T applies directly." },
  {
    s: "unknown techy scope: {scope}",
    c: "NOT-RENDERED",
    why:
      "`set_techy_scope`'s refusal of a scope this build does not know (main.rs). It never " +
      "reaches the DOM, and there are two independent reasons: the only caller is " +
      "`confirmTechyScope`, which sends the `value` of a radio the SHELL ships, so the " +
      "string cannot be reached from the product at all; and `invokeQuiet` swallows a " +
      "refusal and returns null, on which that function repaints every switch from the " +
      "store rather than rendering a message. It exists so a scope is refused by name " +
      "instead of being rounded to an adjacent tier — which would apply the CEO's switch " +
      "somewhere he did not point it — and the sentence is for whoever reads the log.",
  },

  // ---- §7.2: the raw-retention window, in the same Settings group ----------------------
  //
  // Every hint below follows the #techy-hint precedent two rows up: they sit under the
  // control they describe, in the same popover, and they describe what it does rather than
  // report a fault. Nothing here is a state the CEO is being asked to fix — the three radios
  // are RIGHT THERE, and the sentence exists so that picking one is an informed act rather
  // than a guess about what "whichever binds first" will do to his stored output.
  { s: "Keep the stored output", c: "CONTROL", why: "The Settings panel's title over the raw-retention radio group (round 27: its first column)." },
  // ROUND 27: the one Settings panel's three column labels, each a heading over the controls in
  // its column (settings-button.js `addColumn`). Nothing to act on in the words themselves.
  { s: "How it looks", c: "CONTROL", why: "The Settings panel's first column label (round 27), over Theme, Text size, Technical view and stored output." },
  { s: "Working with Rich", c: "CONTROL", why: "The Settings panel's second column label (round 27), over Rich's model, interruptions, Dictation and the phone." },
  { s: "Your company and team", c: "CONTROL", why: "The Settings panel's third column label (round 27), over Company, Home screen, Token spend, Codex reviews, accounts, folders, memory and Updates." },
  { s: "For two weeks", c: "CONTROL", why: "The `two-weeks` radio's label — the shipping default (`config.rs`)." },
  { s: "For three months", c: "CONTROL", why: "The `three-months` radio's label." },
  {
    s: "Nothing is ever removed.",
    c: "CONTROL",
    why:
      "#retention-hint when both axes are `forever`. It describes what the selected radio " +
      "beside it means, and the whole point of saying it plainly is that eviction is an " +
      "`unlink` nothing else in the product would ever mention.",
  },
  {
    s: "of output, whichever comes first.",
    c: "FRAGMENT",
    why:
      "The tail of #retention-hint's two-axis sentence, with the day and byte holes folded " +
      "out by the scraper — it renders as 'Kept for 14 days, or 2.1 GB of output — whichever " +
      "comes first.' Never on its own.",
  },
  {
    s: "Kept until it reaches",
    c: "FRAGMENT",
    why:
      "The head of the other #retention-hint branch — a byte ceiling with no day window, " +
      "reachable only from a hand-edited config.json. Completed by the size and the row below.",
  },
  {
    s: ", oldest first.",
    c: "FRAGMENT",
    why: "The tail of that same sentence. Says which end of the store the ceiling eats from.",
  },
  {
    s: "Removed the stored output from",
    c: "FRAGMENT",
    why:
      "The head of #retention-hint's announcement after a window change actually evicted, " +
      "completed by the day count and 'The records are still there; their output is not.' " +
      "IT IS THE SENTENCE THE WHOLE CONTROL EXISTS FOR: a delete that says nothing is how a " +
      "CEO finds an empty row weeks later and cannot connect it to anything he did.",
  },
  {
    s: "1 earlier day",
    c: "FRAGMENT",
    why: "The singular arm of that count. 'N earlier days' is the plural and is built from the number.",
  },
  {
    s: "Set by hand in config.json, so none of the three is selected.",
    c: "CONTROL",
    why:
      "#retention-hint when the stored window matches no menu entry (`RetentionChoice::Custom`). " +
      "It explains why no radio is checked instead of checking the nearest one — rounding " +
      "would misreport his setting AND the next click on any other control would write the " +
      "rounded value back over it. The fix, if he wants one, is the radio group it sits under.",
  },
  {
    s: "This build can't reach the retention setting.",
    c: "INFORMATIONAL",
    why:
      "main.js's fallback when `raw_retention` is not a registered command — the mock harness, " +
      "or a shell built without them. Same shape and same reasoning as 'The stored output " +
      "isn't reachable in this build.' above: it states the limit rather than showing a radio " +
      "group with nothing behind it, and there is nothing for the CEO to do about which " +
      "commands his build registered.",
  },
  {
    s: "unknown retention choice: {choice}",
    c: "UNREACHABLE",
    why:
      "`set_raw_retention`'s Err. The only caller in the shipped UI is the change handler over " +
      "`input[name=raw-retention]`, whose three values are exactly the three `RetentionChoice::parse` " +
      "accepts — so the refusal arm is real, is tested in Rust, and no path in the webview reaches it.",
  },

  // -------------------------------------------------------------------------------------
  // UPSTREAM MODEL-API FAILURE (`crates/richos-core/src/upstream.rs`, row 3.30, 2026-09-05)
  //
  // On 2026-09-03 the Anthropic API returned `529 Overloaded` and killed four running
  // agents mid-task, plus a fifth on a session limit. The four `UpstreamFault` sentences
  // below are all INFORMATIONAL and all for the same reason: there is no control in RichOS
  // that makes Anthropic less busy or rolls a usage window over early. An ACTIONABLE
  // classification would owe a control, and inventing one would be worse than the silence
  // it replaces. None of them contains an imperative aimed at the reader.
  // -------------------------------------------------------------------------------------
  {
    s:
      "Anthropic's servers are at capacity, so that request never reached Claude. This " +
      "one ends when their capacity frees up. Nothing on this machine brings it back " +
      "sooner.",
    c: "INFORMATIONAL",
    why:
      "`UpstreamFault::Overloaded` — HTTP 529. Its last clause is the half that does the " +
      "work: it says waiting is the only move AND that waiting has no known end, which is " +
      "exactly what separates it from the 429 row below. Before this existed both arrived " +
      "as the same raw `API Error: …` string relayed into the timeline, so the CEO could " +
      "not tell 'this comes back on its own' from 'this comes back when your window rolls " +
      "over'.",
  },
  {
    s:
      "Your Claude usage limit is used up, so that request never reached Claude. Unlike a " +
      "capacity problem, this one ends on a schedule: your plan's usage window has to roll " +
      "over. RichOS was not told what time that is.",
    c: "INFORMATIONAL",
    why:
      "`UpstreamFault::RateLimited` — HTTP 429. It names the schedule because the schedule " +
      "is the whole difference, and it explicitly declines to name a TIME because no " +
      "captured sample carries a reset timestamp or a Retry-After. Stating a wait it cannot " +
      "measure would be the reassuring-fraction defect in sentence form. INFORMATIONAL " +
      "rather than ACTIONABLE: changing a Claude plan happens on Anthropic's website, not " +
      "in this app, so there is no control here to name.",
  },
  {
    s:
      "Claude's API answered with a server error, so that request never reached the model. " +
      "It is on Anthropic's side rather than yours. It carries no schedule.",
    c: "INFORMATIONAL",
    why:
      "`UpstreamFault::ServerError` — any 5xx that is not 529. It says 'no schedule' for " +
      "the same reason the overload row does: the CEO's next decision is whether waiting " +
      "is a plan.",
  },
  {
    s:
      "Claude's API refused that request and RichOS has no name for the reason. Its own " +
      "words are kept with this message rather than summarized.",
    c: "INFORMATIONAL",
    why:
      "`UpstreamFault::Unclassified` — an `API Error:` with a status RichOS has no bucket " +
      "for (a 400, a 401, a status invented after this was written). It exists so an " +
      "unknown fault is NAMED as unknown instead of being folded into whichever known arm " +
      "looked closest, which would tell him to wait for something that is not coming. The " +
      "vendor's own line is quoted after it by `UpstreamFailure::ceo_message`.",
  },
  {
    s: "{} Claude reported: {}",
    c: "FRAGMENT",
    why:
      "`UpstreamFailure::ceo_message` — the fault's own sentence, then the vendor's line " +
      "verbatim. The attribution is load-bearing: an `API Error: 529 …` string arriving as " +
      "an assistant message is otherwise appended to the ledger as Rich's own reply, and " +
      "the CEO reads a vendor diagnostic in Rich's voice with no way to tell it from an " +
      "answer.",
  },
  {
    s: "RichOS tried once and stopped there.",
    c: "FRAGMENT",
    why:
      "The singular arm of `RetryBudget::ceo_message`. Written out rather than composed " +
      "with an 's' so the scrape sees a sentence instead of a stem.",
  },
  {
    s: "RichOS tried {} times and stopped there.",
    c: "FRAGMENT",
    why: "The plural arm of `RetryBudget::ceo_message`. The number is the billed attempt count.",
  },
  {
    s:
      "{} {} Each attempt costs against your Claude usage whether or not it produces an " +
      "answer, so it is not repeating this on its own.",
    c: "FRAGMENT",
    why:
      "`RetryBudget::ceo_message`'s frame: the fault's sentence, the attempts spent, then " +
      "why there will not be more. Four consecutive retries on 2026-09-03 consumed quota " +
      "and produced nothing, so the cost is named rather than implied — a ceiling nobody " +
      "is told about is still a silent retry, it just stops sooner.",
  },
  {
    s: "On disk: {}.",
    c: "FRAGMENT",
    why: "`TurnLoss::ceo_message`'s heading for the list of what survived the failure.",
  },
  {
    s: "what you asked for is saved",
    c: "FRAGMENT",
    why:
      "`TurnLoss::ceo_message`, first clause. Read off the ledger — the prompt is journaled " +
      "before it is delivered — never asserted.",
  },
  {
    s: "the {} characters of the answer that had already arrived are saved",
    c: "FRAGMENT",
    why:
      "`TurnLoss::ceo_message`, second clause. A measured count, because every assistant " +
      "delta is persisted before it is emitted, so the number is a fact about the file.",
  },
  {
    s: "and the {} recorded action(s) for this turn are saved",
    c: "FRAGMENT",
    why:
      "`TurnLoss::ceo_message`, third clause. Actions are claimed before they are executed, " +
      "so the record of what was DONE outlives the lease that did it.",
  },
  {
    s: "Nothing had been written to disk yet for this turn.",
    c: "FRAGMENT",
    why:
      "`TurnLoss::ceo_message` when every count is zero — which is the 2026-09-03 shape " +
      "exactly: each of the five agents died between dispatch and its first tool call. It " +
      "is a sentence rather than a list of zeros, and it is always followed by the " +
      "'Not on disk:' clause.",
  },
  {
    s:
      "Not on disk: everything the session had worked out in its head and had not yet " +
      "said. Asking again starts that part over.",
    c: "FRAGMENT",
    why:
      "`TurnLoss::ceo_message`'s closing clause, and the one that must never be dropped. " +
      "The statement never says 'nothing was lost', because the lease's working context is " +
      "always gone on this failure class and implying otherwise is the defect the row names.",
  },

  {
    s:
      "I was cut off partway through that answer, so what you heard is all I got out. " +
      "I'm still listening.",
    c: "INFORMATIONAL",
    why:
      "`VoiceNotice::ReplyCutOff`, added 2026-09-05 for open-items row 3.30. THE ONLY " +
      "NOTICE IN THIS REGISTRY THAT IS SPOKEN ALOUD AS WELL AS SHOWN, and that is the " +
      "requirement rather than a flourish: in voice mode the CEO's eyes are not on the " +
      "panel. What it replaces was worse than silence — on `rich://turn-error` the shell " +
      "called `voice_speak_end`, which FLUSHES the sentence chunker's tail, so a turn that " +
      "died mid-sentence spoke half a sentence aloud, trailed off, and said nothing " +
      "further. Trailing off is exactly what a person does while thinking, so he waited " +
      "for the rest of an answer that was never coming. " +
      "Two things are load-bearing in the wording. It states the CONSEQUENCE — what he " +
      "heard is all there is — because the alternative leaves the question open. And it " +
      "ends with a status rather than 'ask me again': the affordance for asking again is " +
      "the open microphone, there is no button to point at, and an imperative with no " +
      "control is a request wearing a status's clothes — the same reason `SoundButNoWords` " +
      "ends with \"Voice is still on.\" INFORMATIONAL for that reason and not because " +
      "nothing happened. The REASON (a 529, a 429) is a separate sentence supplied by " +
      "`richos-core`'s `upstream.rs` and classified above; voice never invents one.",
  },
  // -------------------------------------------------------------------------------------
  // REACHABILITY (`crates/richos-core/src/reachability.rs`, row 3.30, 2026-09-05)
  //
  // All three are UNREACHABLE, and that classification is the honest one rather than a
  // parking space. The module's only caller today is
  // `examples/reachability_probe.rs` — a `cargo run` operator tool that refuses to send
  // anything without `--spend`. No Tauri command exposes it and no path in the shipped
  // webview reaches these sentences. The module exists so that the FIRST surface to report
  // a reachability status cannot earn it with a cheap ping; when that surface is built,
  // these rows get reclassified against it and measured for contrast then.
  //
  // The fourth arm, `Failed`, mints no literal of its own — it returns
  // `UpstreamFault::ceo_message()`, which is already classified above.
  // -------------------------------------------------------------------------------------

  // =======================================================================================
  // THE SIX FILES THE INVENTORY COULD NOT SEE UNTIL 2026-09-05
  // =======================================================================================
  //
  // `lib/state-strings.js` read three files — index.html, main.js, timeline.js — while
  // `index.html` shipped nine `<script src>` tags and the tree held twelve product files.
  // Everything from here down was OUTSIDE the affordance rule entirely: a state in any of
  // these could have asked the CEO to do something with no control anywhere near it and
  // this suite would have reported green over it.
  //
  // The source list is derived now (`lib/ui-sources.js`), so these arrived as 55
  // unclassified states the moment the derivation landed, and each one is answered below.
  // They are grouped by file rather than by bucket, because what is worth reading here is
  // which surface had no gate over it — the buckets are on every row anyway.

  // ---- updates.js — the update surface, CEO ruling §26 ----------------------------------
  //
  // THE ONE THAT MATTERS MOST. §26 governs this file, and the clause it turns on is that
  // the update affordance must not be ACTIONABLE while work is running. The gate that would
  // check whether that state names its control could not see the file the state lives in.
  {
    s: "The update did not complete.",
    c: "ACTIONABLE",
    control: "#update-check",
    fixture: "updates-failed",
    why:
      "The `failed` headline for every failure that is not a refused signature. He can act: " +
      "`paint()` keeps `#update-check` visible in `failed` and relabels it 'Try again'. A " +
      "REFUSED SIGNATURE is the deliberate exception — `isSignature(v)` leaves the label as " +
      "'Check for updates' rather than inviting a retry of a security check that will refuse " +
      "identically — and it still has a control, so the row holds in both.",
  },
  {
    s: "It will activate automatically next time RichOS opens. Your work will continue uninterrupted.",
    c: "INFORMATIONAL",
    fixture: "updates-ready",
    why:
      "The `ready` sub-line, and it CHANGED CLASS on 2026-09-10 rather than merely changing " +
      "words. It read 'Restart when you are ready — nothing is lost.', which was an offer, " +
      "and it was ACTIONABLE because `#update-relaunch` stood directly under it. Commit " +
      "01e9b8d8 removed that button from `paint()` — an update now activates at the next " +
      "launch instead of asking him to restart — so the state stopped being one he acts on " +
      "and became one RichOS reports. INFORMATIONAL for the same reason the §26 waiting " +
      "sentence is: the control is REMOVED by design rather than missing, and nothing is " +
      "asked of anyone. Not NEEDS-SOMEONE-ELSE either — the party that will act is RichOS.",
  },
  {
    s: "This update will activate next time RichOS opens. Your work will continue uninterrupted.",
    c: "INFORMATIONAL",
    fixture: "updates-waiting-ready",
    why:
      "CEO ruling §26, and the reason this file had to become visible to this rule. RichOS " +
      "is working, an update is staged, and the restart control is REMOVED rather than " +
      "disabled — 'instead of a regular update button, they'd get some other visual cue but " +
      "not an actionable thing'. So there is deliberately nothing to press, and the sentence " +
      "is INFORMATIONAL rather than ACTIONABLE: it is RichOS saying it will act by itself. " +
      "Not NEEDS-SOMEONE-ELSE either — nobody is being waited on but RichOS. It said 'I'll " +
      "wait to restart until everything has finished' until 01e9b8d8 ended the restart.",
  },
  {
    s: "I'll wait until everything has finished, so nothing will be interrupted.",
    c: "INFORMATIONAL",
    fixture: "updates-waiting-available",
    why:
      "The same ruling in the `available` state, and mode-proof on purpose: it does not say " +
      "the button comes back and it does not say RichOS will install by itself, because each " +
      "of those is true of exactly one of the two update modes.",
  },
  {
    s:
      "There is no update server yet, so RichOS cannot check for new versions. Where updates " +
      "are published has not been decided.",
    c: "INFORMATIONAL",
    fixture: "updates-unconfigured",
    why:
      "The `unconfigured` state, and the honest one: this build points at a placeholder " +
      "endpoint. NOT ACTIONABLE — `paint()` disables `#update-check` in exactly this state, " +
      "so there is no control and the row does not claim one. NOT NEEDS-SOMEONE-ELSE either, " +
      "and that is the interesting half: there is no party to name. It is not an operator's " +
      "setting he could be pointed at, it is a decision the RichOS project has not taken, so " +
      "a sentence naming 'whoever set RichOS up' would be inventing an owner. It states the " +
      "fact and stops, which is what an INFORMATIONAL state is for.",
  },
  {
    s: "RichOS has not checked for updates yet.",
    c: "INFORMATIONAL",
    fixture: "updates-idle",
    why:
      "The `idle` state on a launch that has not reached its three-second check. 'Never " +
      "checked' is deliberately a DIFFERENT state from 'checked, and you are current' — a " +
      "row that collapsed the two would be silent about an updater that had stopped running.",
  },
  {
    s: "Checking for updates…",
    c: "INFORMATIONAL",
    why: "The `checking` state. Transient, self-resolving, and nothing is asked of anyone.",
  },
  {
    s: "Checking and preparing the update…",
    c: "INFORMATIONAL",
    why:
      "The `installing` headline. Bytes are already moving; nothing is waiting on him. It " +
      "says PREPARING rather than installing since 01e9b8d8, because the bundle is staged " +
      "for the next launch rather than swapped underneath a running app.",
  },
  {
    s: "RichOS is confirming this update was signed by us.",
    c: "INFORMATIONAL",
    why:
      "The `installing` sub-line, and it is on screen for a reason: the signature check is " +
      "the property the whole updater rests on, and a step nobody is told about is a step " +
      "nobody misses when it stops happening.",
  },
  {
    s: "Still working. A larger update takes a little longer to check.",
    c: "INFORMATIONAL",
    why: "After eight seconds of checking, the row explains the ongoing wait while the elapsed time keeps advancing.",
  },
  {
    s: "Nothing for you to do. RichOS restarts by itself.",
    c: "INFORMATIONAL",
    why: "The checking row explains what happens after verification and staging.",
  },
  {
    s: "signed by us",
    c: "INFORMATIONAL",
    why: "The Checked step describes the signature verification completed before restart.",
  },
  {
    s: "Updating RichOS ·",
    c: "FRAGMENT",
    why: "The closed-menu cue adds the checking timer and opens the update row when pressed.",
  },
  {
    s: "Updated to RichOS",
    c: "FRAGMENT",
    why: "The one-time arrival notice adds the running version beside the changelog link.",
  },
  {
    s: "RichOS cannot tell what state the update is in.",
    c: "INFORMATIONAL",
    why:
      "The `default` arm — a state the backend sent that this file does not know. It reports " +
      "itself as unknown, which the file's own comment calls the alternative to 'the single " +
      "worst answer this file could give', namely falling back to 'up to date'. `#update-" +
      "check` is visible and enabled here, so he is not stuck; the sentence itself asks " +
      "nothing and claims nothing.",
  },
  {
    s: "It has been ready for a day.",
    c: "INFORMATIONAL",
    why:
      "`readyFor()` at exactly one day. It appears only after a day and never under one, so " +
      "it is not a line that is always there, and it is a fact rather than a nudge — the " +
      "control it would nudge toward is either present already or deliberately absent.",
  },
  {
    s: "Check for updates",
    c: "CONTROL",
    why: "`#update-check`'s label in every state but a non-signature failure, where it reads 'Try again'.",
  },
  {
    s: "Show the technical reason",
    c: "CONTROL",
    why: "`#update-why`'s collapsed label — the vendor's own error text, one press behind the sentence.",
  },
  {
    s: "Hide the technical reason",
    c: "CONTROL",
    why: "The same button once expanded. Both labels ship, so both are in the inventory.",
  },
  {
    s: "Downloading the update",
    c: "CONTROL",
    why:
      "The `aria-label` of `#update-progress`. It is the accessible name of an element, which " +
      "is what this bucket is for — but the element is a `progressbar`, not something to " +
      "press, so it names no affordance and needs none.",
  },
  {
    s: "Open the update settings.",
    c: "CONTROL",
    why:
      "The tail of `#update-cue`'s accessible name, composed as `said + ' Open the update " +
      "settings.'`. The visible label is a STATEMENT ('RichOS 0.1.2 is available.') and a " +
      "button's name should say what pressing it does, so the name is the statement plus the " +
      "act — WCAG 2.5.3 'Label in Name' is why the visible words come first and verbatim.",
  },
  {
    s: "See what’s new",
    c: "CONTROL",
    why:
      "`#update-notes`'s visible label (updates.js `changelogLink`, round 34): the link after " +
      "Check for updates on the Updates line. It is itself the control: a click or Enter opens " +
      "the RichOS changelog in the default browser through the `open_external` allowlist key, " +
      "as the setup sheet's pricing link does.",
  },
  {
    s: "See what’s new (opens in your web browser)",
    c: "CONTROL",
    why:
      "`#update-notes`'s `aria-label`: the visible words first (WCAG 2.5.3 'Label in Name'), " +
      "then where the link goes. The accessible name of the same link, not a state.",
  },
  {
    s: "You are running",
    c: "FRAGMENT",
    why: "`'You are running ' + currentVersion + '.'` — the `available` sub-line's tail, never alone.",
  },
  {
    s: "You are still running RichOS",
    c: "FRAGMENT",
    why: "`'You are still running RichOS ' + currentVersion + '.'` — the `failed` sub-line.",
  },
  {
    s: "It has been ready for",
    c: "FRAGMENT",
    why: "`'It has been ready for ' + days + ' days.'` — the plural arm of `readyFor()`.",
  },
  {
    s: "1 minute ago",
    c: "FRAGMENT",
    why: "`when()`'s singular arm, composed into `'Checked ' + when(...) + '.'` and never rendered alone.",
  },
  {
    s: "is up to date.",
    c: "FRAGMENT",
    why: "`current + ' is up to date.'` — the `upToDate` headline's tail.",
  },
  {
    s: "is ready to install.",
    c: "FRAGMENT",
    why: "`waitingSaid()`'s `available` head: `version + ' is ready to install.'`.",
  },
  {
    s: "is ready for the next launch.",
    c: "FRAGMENT",
    why:
      "One literal, used by both `waitingSaid()`'s `ready` head and `sub()`'s `ready` " +
      "headline: `version + ' is ready for the next launch.'`. It read 'is installed and " +
      "needs a restart.' until 01e9b8d8 — the same sentence making a promise the product " +
      "stopped keeping, because there is no restart to need.",
  },

  // ---- the relaunch into a downloaded update (CEO feedback 2026-10-06, item 1) ---------
  {
    s: "Restarting into RichOS",
    c: "FRAGMENT",
    why:
      "The restarting headline of the countdown card. The notice appears before `updates.rs` relaunches into an " +
      "update this app downloaded once nothing is running. tests/updates.js check 22.",
  },
  {
    s: "Nothing for you to do. Your window and conversation will be right where you left them.",
    c: "INFORMATIONAL",
    fixture: null,
    why:
      "The countdown card's description: RichOS is about to quit and " +
      "come back on the new version, by itself, within seconds. Nothing is asked of anyone and " +
      "there is no control to offer: the relaunch is the product acting on the CEO's own words " +
      "('the app should automatically re-launch immediately after downloading the new " +
      "version'). tests/updates.js check 22 renders it.",
  },
  {
    s: "Nothing is running, so RichOS will restart into it in a moment.",
    c: "INFORMATIONAL",
    fixture: null,
    why:
      "The `ready` sub line for an update this app downloaded while nothing runs, for the " +
      "instant before `restarting` arrives. A statement of what RichOS does next; no request.",
  },
  {
    s: "RichOS will restart into this update as soon as that work is done. Nothing will be interrupted.",
    c: "INFORMATIONAL",
    fixture: null,
    why:
      "The work gate's clause for a `ready` update this app downloaded while a turn or worker " +
      "runs, in the row and in the waiting cue: the relaunch waits for the work and then " +
      "happens by itself (`updates.rs` watcher). INFORMATIONAL for the reason the other " +
      "waiting sentences are: the control is removed by design and nothing is asked of anyone. " +
      "tests/updates.js check 22.",
  },

  // ---- update_startup.rs — the activation that runs BEFORE there is a webview -----------
  //
  // NINE STRINGS, ONE CLASSIFICATION, AND THE REASON IS ONE CALL SITE. `update_startup::
  // prepare()` runs at main.rs:898, ahead of home resolution, leases, Tauri and every native
  // worker — its own header says so. Its whole error type is `Result<_, String>`, and
  // main.rs:900-903 is the only thing that ever reads one:
  //
  //     Err(error) => { eprintln!("[richos] application startup: {error}"); return; }
  //
  // `eprintln!` then `return`, before a window exists. So not one of these sentences can
  // reach the DOM, and NOT-RENDERED is the honest class rather than a convenient one — the
  // claim is checkable at that line and fails the moment somebody routes one to the webview.
  //
  // WHAT THAT MEANS FOR THE PERSON, said here rather than filed as covered: an activation
  // that fails this way is an app that does not open, with the reason on a stderr stream
  // nobody is reading. That is a product question about a startup path, not a gap in this
  // rule, and this rule is the wrong place to fix it. It is named in the QA report that
  // added these rows so it is somebody's rather than nobody's.
  {
    s: "Update redirect did not enter an application bundle.",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:52, when the redirected executable is not inside a bundle. Read only by main.rs:900-903 — `eprintln!` and return, before Tauri starts.",
  },
  {
    s: "Application home is unavailable.",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:55, when `HOME` is unset. Same single call site, same `eprintln!` and return, no webview yet.",
  },
  {
    s: "Redirected update changed application data scope.",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:62 — a redirect that would move the user's data. Refused before anything opens; main.rs:900-903 prints it and returns.",
  },
  {
    s: "Invalid update session descriptor.",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:69, on an unparseable inherited `RICHOS_UPDATE_SESSION_FD`. Never leaves stderr.",
  },
  {
    s: "Update activation needs recovery before the app can start: {error}",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:92. A `{error}` Debug hole for an engineer, and unreachable by the webview besides — main.rs returns rather than opening a window.",
  },
  {
    s: "redirected executable disagrees with its verified release",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:105 — the identity check that stops a swapped binary. Fails the launch on stderr; nothing renders it.",
  },
  {
    s: "Changed application cannot redirect to an older release",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:111, refusing a downgrade. Same call site, same stderr-and-return.",
  },
  {
    s: "Changed application has no publication receipt.",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:125 — an activated bundle with no receipt to check. Refused before the window opens.",
  },
  {
    s: "The activated application could not start: {error}",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:132, when the re-executed bundle will not run. The last thing this process does is print it.",
  },
  {
    s: "Could not recover the application installation: {error}",
    c: "NOT-RENDERED",
    why: "`prepare()` at update_startup.rs:107, when `remember_installation` cannot finish an interrupted move into Applications or record where the app is installed. Same single call site as the rows above: main.rs hands it to `startup_alert::cannot_start` (stderr and startup.log) and exits 1 before any webview exists.",
  },

  {
    s: "app setup after opening the native splash: {error}",
    c: "NOT-RENDERED",
    why:
      "The diagnostic first argument to `startup_alert::cannot_start` in the native startup " +
      "worker. It records the error in stderr and startup.log. The alert uses the separate " +
      "plain-language sentence passed alongside it.",
  },

  {
    s: "Window services require the main thread",
    c: "NOT-RENDERED",
    why:
      "The AppKit service dispatch checks its thread before touching a window. If the " +
      "dispatch fails that check, startup_alert records this detail in the startup log.",
  },

  // ---- startup_alert.rs — the surface the nine rows above did not have -----------------
  //
  // WHAT CHANGED UNDER THE NINE ROWS ABOVE, said here because their line numbers and their
  // "stderr and return" wording predate it. echo-opus-st1 (b052f0b0, merged 2026-09-10)
  // routed that call site through `startup_alert::cannot_start` (now main.rs:934): the
  // engineer's sentence — which is where the nine strings above go — is written to stderr
  // AND to `~/Library/Logs/RichOS/startup.log`, the process exits 1 rather than 0, and the
  // person gets a native system alert carrying ONE fixed sentence instead. So the nine are
  // still NOT-RENDERED, now for a stronger reason: they are the log's text, and the screen
  // shows a different, deliberately generic sentence.
  //
  // The two constants below are what that alert says, and they ARE read by the person —
  // so NOT-RENDERED here means exactly the bucket's definition, "never reaches the DOM",
  // and must not be read as "nobody sees it". The surface is `CFUserNotificationDisplayAlert`
  // (`show_alert`, startup_alert.rs:408-503), raised only while the app has no window (armed
  // at `install`, disarmed at boot complete). This WebKit suite cannot render a CoreFoundation
  // alert, so the rule's question is answered on that surface instead, and the answer is
  // recorded here so a reviewer can check it: the alert carries "OK" and "Show Details", and
  // "Show Details" reveals the log in Finder (`/usr/bin/open -R`, startup_alert.rs:492-499).
  // Classified by echo-opus-ci1; these two are what turned `affordances.js` red on main,
  // first at the echo-opus-st1 merge 8cb30972 (ui-suite-ci run 34458859801).
  {
    s: "RichOS could not open",
    c: "NOT-RENDERED",
    why:
      "`startup_alert::HEADLINE` (startup_alert.rs:150) — the header of the native alert for " +
      "every member of the can't-open class. Read by the person, never by the DOM: it is " +
      "shown only while there is no window to render anything in. See the section note for " +
      "what the alert offers him.",
  },
  {
    s:
      "RichOS ran into an unexpected problem while starting up and closed itself rather " +
      "than open a window that would not work.",
    c: "NOT-RENDERED",
    why:
      "`startup_alert::PANIC_SENTENCE` (startup_alert.rs:155), the body the panic hook " +
      "passes to `cannot_start` for any panic before boot completes. Same native alert, " +
      "same two buttons, and the log's path is appended to it by `person_message` " +
      "(startup_alert.rs:238) so the details are named on the surface itself. Nothing in " +
      "it asks him to act; the fault is not his.",
  },

  // ---- the two remaining update strings, and they are NOT alike -------------------------
  {
    s: "RichOS could not prepare this update.",
    c: "ACTIONABLE",
    control: "#update-check",
    fixture: "updates-install-failed",
    why:
      "`INSTALL_HEADLINE` in updates.rs (`Failure::of_journal`) — the `failed` state with kind " +
      "`install`, which is every update-record or staging failure that is not a refused " +
      "signature and not a busy record (the row below). He can " +
      "act, and the control is the same one the network failure names: `isSignature(v)` is " +
      "false here, so `paint()` keeps `#update-check` visible and relabels it 'Try again'. " +
      "It gets its OWN fixture rather than borrowing `updates-failed`, because the row " +
      "claims this headline renders with that control and the network fixture renders a " +
      "different headline.",
  },
  {
    s: "RichOS is busy with another update task. Try again in a minute.",
    c: "ACTIONABLE",
    control: "#update-check",
    fixture: "updates-busy",
    why:
      "`BUSY_HEADLINE` in updates.rs, the `failed` state with kind `busy`: the update record's " +
      "lock stayed held for the updater's whole wait (`richos_user_update::PUBLICATION_WAIT`, " +
      "5 s) by another part of RichOS. Nothing failed, so it is said as busy; until 2026-10-21 " +
      "this was 'RichOS could not prepare this update.' over 'Resource temporarily unavailable " +
      "(os error 35)' on a plain check. He can act: `isSignature(v)` is false, so `paint()` " +
      "keeps `#update-check` visible as 'Try again', which the sentence names.",
  },
  {
    s: "Password-free application updates are not implemented on this platform.",
    c: "UNREACHABLE",
    why:
      "updates.rs:593, and the guard above it is the whole reason: the literal is inside " +
      "`#[cfg(not(target_os = \"macos\"))]`, so it is not compiled into the build this app " +
      "ships. RichOS is macOS-only at v1 — `app/README.md` and `windows-companion-ci.yml` " +
      "both say so — which makes this a sentence that exists for a port that does not exist " +
      "yet. UNREACHABLE rather than NOT-RENDERED: it WOULD render on the update row if such " +
      "a build were ever made, and on that day it needs a class of its own and a party.",
  },

  // ---- the way back off a bad release (2026-09-20) --------------------------------------
  //
  // SIX STRINGS, AND NOT ONE OF THEM ASKS ANYTHING OF HIM. That is the point of the
  // classification rather than an accident of wording: the ACT is the "Go back to <version>"
  // control, which `paint()` offers in `idle`/`upToDate`/`available`/`failed`; everything
  // below is what the row says AFTER he has pressed it, while RichOS does the rest. The same
  // shape, and the same classes, as the update sentences directly above — a rollback and an
  // update are one exchange of two directories, and a surface that treated them as two
  // different kinds of event would eventually describe them inconsistently.
  {
    s: "RichOS will go back to",
    c: "FRAGMENT",
    why:
      "One literal used three times — `sentences()`'s `ready` headline, `cue()`'s pill and " +
      "`waitingSaid()`'s `ready` head — always completed with the version and 'when you " +
      "next open it.'. The counterpart of 'is ready for the next launch.' on the way down, " +
      "and deliberately a different sentence rather than the same one with a smaller " +
      "number: 'ready' says something arrived, and going back is not an arrival.",
  },
  {
    s: "when you next open it.",
    c: "FRAGMENT",
    why:
      "The tail of the sentence above (updates.js:263 and :781). Split only by the version " +
      "in the middle; it never appears alone.",
  },
  {
    s: "It will go back automatically next time RichOS opens. Your work will continue uninterrupted.",
    c: "INFORMATIONAL",
    fixture: "updates-rolling-back",
    why:
      "The `ready` sub-line for a staged rollback, and INFORMATIONAL for exactly the reason " +
      "its update twin four hundred lines above is: the control is REMOVED by design rather " +
      "than missing, nothing is asked of anyone, and the party that will act is RichOS at " +
      "the next launch. Not NEEDS-SOMEONE-ELSE — nobody is being waited on.",
  },
  {
    s: "RichOS is confirming this earlier version was signed by us before preparing it for the next launch.",
    c: "INFORMATIONAL",
    why:
      "The `installing` sub-line while a rollback is verified. Its update twin says 'this " +
      "update'; this one says 'this earlier version', because THE SIGNATURE CHECK IS THE " +
      "SAME CHECK and the sentence has to be able to say so without calling a downgrade an " +
      "update. Bytes are already moving; nothing is waiting on him.",
  },
  {
    s: "Checking and preparing RichOS",
    c: "FRAGMENT",
    why:
      "The `installing` headline for a rollback, completed with the version and an ellipsis " +
      "(updates.js:254). The update arm says 'the update' and has nothing to name; this one " +
      "names the version, because 'preparing the update' over a downgrade would be wrong.",
  },
  {
    s: "Going back to an earlier version is not implemented on this platform.",
    c: "UNREACHABLE",
    why:
      "updates.rs's `rollback`, inside `#[cfg(not(target_os = \"macos\"))]` exactly as the " +
      "'Password-free application updates' row above is, and for the same reason: the " +
      "literal is not compiled into the build this app ships. It is worded as its own " +
      "sentence rather than reusing that one because a person meeting it is asking about a " +
      "different act. Same day as that row's port, same class, same party.",
  },

  // ---- home.js — the home screen the CEO lands on ---------------------------------------
  {
    s:
      "Every button shows a number and clicking one slides that company's name out. Give a " +
      "button its own label here instead or take it off the home screen. This changes the " +
      "button only. The company itself and everything filed under it stay exactly as they " +
      "are.",
    c: "ACTIONABLE",
    control: "#home-prefs-list input.home-prefs-label",
    fixture: "home-prefs",
    why:
      "The company-buttons dialog's note, and it is an instruction in two clauses — 'Give a " +
      "button its own label here instead, or take it off the home screen'. Both controls are " +
      "in the same dialog: the text box named here, and the checkbox beside it. The text box " +
      "is the one the first clause points at and the one whose absence would make the " +
      "sentence a lie.",
  },
  {
    s: "I couldn't draw the picture on this display. Everything else works.",
    c: "INFORMATIONAL",
    why:
      "`degrade()` — no WebGL, a script that would not load, a shader that would not " +
      "compile. Deliberately not ACTIONABLE and deliberately not an apology with a retry " +
      "button: there is nothing he can do about a display that cannot run the composition, " +
      "and the second clause is the part that matters, because the way through to the app " +
      "stays reachable. `loading.style.pointerEvents = 'none'` is that promise in code.",
  },
  {
    s: "This is what your home screen could look like once Rich knows enough about you and your business.",
    c: "INFORMATIONAL",
    why:
      "The note under the demonstration composition. On an open-source launch it is the " +
      "first sentence a stranger reads inside RichOS, and it deliberately carries no " +
      "asterisk, no 'demo mode' and nothing to dismiss.",
  },
  {
    s: "None of this light is yours yet.",
    c: "INFORMATIONAL",
    why:
      "The ghost's line under the core at none of his records (round 11.4 v2, CEO 2026-11-02), " +
      "said only when the backend positively said he has none. It states a fact and there is " +
      "nothing for him to press: what lights the field is Rich learning from him.",
  },
  {
    s: "Behind is an example loro after a year of work, dimmed so it cannot be taken for your own. Yours is empty. The first thing Rich learns from you lights up inside it, in gold.",
    c: "INFORMATIONAL",
    why: "The second line of the same ghost note: what the dim shape is and what will happen first.",
  },
  {
    s: "One of these lights is yours.",
    c: "INFORMATIONAL",
    why: "The ghost note at one record of his (round 11.4 v2). A statement of what is on screen.",
  },
  {
    s: "of these lights are yours.",
    c: "FRAGMENT",
    why: "`count + ' of these lights are yours.'` at two to four records: the number is joined in `onFieldCount`.",
  },
  {
    s: "The cold shape is still the example. Only the gold is you.",
    c: "INFORMATIONAL",
    why: "The ghost note's second line at one to four records.",
  },
  // ---- home-growth.js — the home screen's stages (round 75) ----
  { s: "Watch it grow", c: "CONTROL", why: "The replay's button on the legend's Yours row, alone at the bottom left from 2,500 memories and under a stage's sentence (round 75, #home-grow, #home-grow-solo, #home-moment-grow)." },
  { s: "See it finished", c: "CONTROL", why: "The button on the legend's Example row that lights the example for ten seconds (round 75, #home-finished)." },
  { s: "End the example", c: "CONTROL", why: "What #home-finished says while the example is lit: the way out." },
  { s: "How this picture grows", c: "CONTROL", why: "The accessible name and the heading of the card the distance line opens (#home-growth-card)." },
  { s: "Move through it. Click a light.", c: "ACTIONABLE", control: "#home-gl", fixture: null, why: "The invitation under the first-run banner's sentence (round 75, 2.1). What it invites is the picture itself, on the same screen: the canvas he moves through and clicks." },
  { s: "not a stage of the home picture", c: "NOT-RENDERED", why: "`main.rs::home_stage_reached` refusing a stage outside 1 to 6 or an empty name. The home screen is the only caller and drops the refusal (`home-growth.js`, `tellRich`); nothing displays it." },
  { s: "That was the example. This light is the first of the real ones and the shape behind it is where they are going.", c: "INFORMATIONAL", why: "The handover's sentence under the core, once, at the first hire (round 75, 2.2)." },
  { s: "The lights are joined now.", c: "INFORMATIONAL", why: "The sentence when stage 2 is crossed (round 75, 3.6); Watch it grow is offered under it." },
  { s: "The first territory is in its own color.", c: "INFORMATIONAL", why: "The sentence when stage 3 is crossed." },
  { s: "The river is running from the sources.", c: "INFORMATIONAL", why: "The sentence when stage 4 is crossed." },
  { s: "Every territory is in color and the core is lit.", c: "INFORMATIONAL", why: "The sentence when stage 5 is crossed." },
  { s: "The example is gone. Everything on this screen was earned.", c: "INFORMATIONAL", why: "The sentence when stage 6 is crossed." },
  { s: "It grows from real work with Rich: every decision made, every source handed to Rich, every job a specialist finishes. Nothing in it is made up. Nothing in it is ever taken away.", c: "INFORMATIONAL", why: "The three sentences at the foot of the card behind the distance line (round 75, 3.3)." },
  // ---- home-video.js — Make a video on the home screen (round 77) ----
  { s: "Make a video", c: "CONTROL", why: "The button in the top right corner of the home screen, beside the settings button, and the name of the panel of choices it opens (round 77, #home-video, #home-video-choices)." },
  { s: "When I stop it", c: "CONTROL", why: "A choice under Recording stops: the screen is recorded until he presses Stop." },
  { s: "with your voice", c: "FRAGMENT", why: "A part of the sheet's line under its heading, joined with ' · ' in `openSheet`: the length, with your voice or no sound, with the mouse pointer or no mouse pointer, the size." },
  { s: "with the mouse pointer", c: "FRAGMENT", why: "The same line: the video was made with the pointer shown." },
  { s: "no mouse pointer", c: "FRAGMENT", why: "The same line: the video was made with the pointer hidden." },
  { s: "Your microphone is on", c: "INFORMATIONAL", why: "Under the count when he chose the microphone, with the bars that move with his voice." },
  { s: "The film plays once, from your first light to today and the recording stops when it ends.", c: "INFORMATIONAL", why: "The sentence under Recording stops for By itself: what that choice does." },
  { s: "This screen is recorded while you move through it, until you press Stop.", c: "INFORMATIONAL", why: "The sentence under Recording stops for When I stop it: what that choice does. Stop is #home-video's label while it records." },
  { s: "This window was not given a microphone. The video will have no sound.", c: "ACTIONABLE", control: '.hv-seg[aria-label="Microphone"] button', fixture: null, why: "Under the Microphone row when the Mac gave no microphone (round 77's own sentence). The row's On is beside it to try again, and Start recording records without sound." },
  { s: "This Mac could not record the window, so there is no file to play here.", c: "ACTIONABLE", control: ".hv-sheet .hv-plain", fixture: null, why: "On the sheet in place of the player when the webview has no recorder or gave no file. Record again and Discard are under it." },
  { s: "The video could not be saved there. Choose another folder.", c: "ACTIONABLE", control: ".hv-sheet .hv-main", fixture: null, why: "`home_video.rs` WOULD_NOT_SAVE (and the page's own words for a save that failed without a sentence), on the sheet above Save video, which opens the save window again." },
  { s: "There is no video to save. Record it again.", c: "ACTIONABLE", control: ".hv-sheet .hv-plain", fixture: null, why: "`home_video.rs` NO_VIDEO: the window handed over no bytes. Shown on the sheet where Saved to stands; Record again is under it." },
  // ---- video-anywhere.js — Make a video, anywhere in the app (round 79). Its other lines are the home screen's, above. ----
  { s: "RichOS is recorded while you use it, on every screen you go to, until you press Stop.", c: "INFORMATIONAL", why: "The sentence under the two choices the button in the heading of Settings opens (round 79, #video-anywhere-choices): what Start recording does. Stop is #video-anywhere-stop's label while it records." },
  { s: "path, circle, ellipse, rect, line, polyline, polygon", c: "NOT-RENDERED", why: "A selector: the shapes of a drawing the recorder's painter draws into the video (`video-anywhere.js`, `paintSvg`). Never text on the screen." },
  { s: "defs, mask, clipPath, symbol", c: "NOT-RENDERED", why: "A selector: the parts of a drawing the recorder's painter leaves out (`video-anywhere.js`, `paintSvg`). Never text on the screen." },
  { s: "Yours, in gold and in color", c: "FRAGMENT", why: "The legend's first words since his lights take their finished color from stage 3; the rest of the line is built beside it." },
  { s: "the first one is the first light", c: "FRAGMENT", why: "The distance line at no memories; the chevron is built beside it." },
  { s: "the first light", c: "FRAGMENT", why: "What stage 1 switches on, joined into its row of the card." },
  { s: "the lights are joined", c: "FRAGMENT", why: "What stage 2 switches on, joined into its row of the card." },
  { s: "the first territory in its own color", c: "FRAGMENT", why: "What stage 3 switches on, joined into its row of the card." },
  { s: "the river runs from the sources", c: "FRAGMENT", why: "What stage 4 switches on, joined into its row of the card." },
  { s: "every territory in color, the core lit", c: "FRAGMENT", why: "What stage 5 switches on, joined into its row of the card." },
  { s: "the example is gone", c: "FRAGMENT", why: "What stage 6 switches on, joined into its row of the card." },
  {
    s: "Example, not yours · a finished loro, dimmed, for scale",
    c: "INFORMATIONAL",
    why:
      "The legend's line naming the dim shape, on for exactly as long as the shape is " +
      "(round 11.4 v2). Nothing to press: it labels what is there.",
  },
  {
    s: "· everything Rich has learned from you",
    c: "FRAGMENT",
    why: "The legend's other line; its first word, 'Yours', is a separate bold element built beside it.",
  },
  {
    s: "RichOS company memory",
    c: "NOT-RENDERED",
    why: "`meta.name` of the ghost's merged dataset (`field-ghost.js`): a storage key's name, never drawn.",
  },
  {
    s: "v2 The Ghost",
    c: "NOT-RENDERED",
    why: "`VARIANT_GHOST.name` in `home.js`: the engine's label for its constants, never drawn.",
  },
  {
    s: "I can't read your companies right now, so there is nothing to change here yet.",
    c: "INFORMATIONAL",
    fixture: "home-prefs-no-entities",
    why:
      "`prefsFoot()` with zero rows — the backend has not answered, or answered with " +
      "nothing. It is INFORMATIONAL rather than a failure with a retry because the read " +
      "retries itself and the dialog is already open on his own action; what it must not do " +
      "is render an empty list and let him think he has no companies.",
  },
  {
    s: "With one company shown, the buttons are off the home screen. A row of one is just noise.",
    c: "INFORMATIONAL",
    why:
      "`prefsFoot()` at one visible row. The CEO's rule — 'the company buttons should only " +
      "appear if the user has more than one company' — stated where the control that " +
      "produced it is, so a row disappearing is explained rather than mysterious.",
  },
  {
    s: "With no companies shown, the buttons are off the home screen.",
    c: "INFORMATIONAL",
    why: "The same line at zero visible rows, said without the aside that only fits the one-row case.",
  },
  {
    s: "RichOS: go to the home screen",
    c: "CONTROL",
    why:
      "The rail wordmark's accessible name once `bindWordmark()` gives it `role=button`. It " +
      "is the CEO's own instruction — 'a click on the logo (in the upper left corner) brings " +
      "the user back to the home screen' — and the name says where it goes rather than what " +
      "it is a picture of.",
  },
  {
    s: "Which company this picture is of",
    c: "CONTROL",
    why:
      "`#home-entities-label`, the accessible name of the entity row's `role=group`. It " +
      "labels a set of controls; it is not a state anything can be in.",
  },
  {
    s: "Company buttons on the home screen",
    c: "CONTROL",
    why:
      "`#home-prefs-title`, and the dialog's own accessible name through `aria-labelledby`. " +
      "A heading that names the surface it opens, not a state the surface can be in.",
  },
  {
    s: "button says on the home screen",
    c: "FRAGMENT",
    why:
      "`'What the ' + name + ' button says on the home screen'` — each label box's accessible " +
      "name, composed around the company's name and never rendered without it.",
  },
  {
    s: "showing on the home screen.",
    c: "FRAGMENT",
    why: "`shown + ' of ' + rows.length + ' showing on the home screen.'` — `prefsFoot()`'s ordinary arm.",
  },
  {
    s: "did not load",
    c: "NOT-RENDERED",
    why:
      "`new Error(src + ' did not load')` in the script loader. It reaches `state.fieldError` " +
      "and stops there: `degrade()` records the reason and paints its own fixed sentence, so " +
      "no path puts this text on screen. Verified by reading every use of `state.fieldError` " +
      "— it is written at home.js:815 and :1234 and read nowhere.",
  },
  {
    s: "the picture did not start within 8 seconds",
    c: "NOT-RENDERED",
    why:
      "`settled()`'s deadline rejection, and the bound on how long the honest failure can " +
      "take. Same path as above: it becomes `state.fieldError`, which nothing renders.",
  },
  {
    s: "the home screen would not build:",
    c: "NOT-RENDERED",
    why:
      "The `start()` catch. A home screen that will not build leaves NOTHING behind and the " +
      "app boots normally, so there is no surface for this to be printed on — which is the " +
      "posture `splash.js` takes for the same reason.",
  },

  // ---- home/field-engine.js — the WebGL composition's own text --------------------------
  {
    s: "loro · <span class=\"v\" data-k=\"months\"></span> months · <b><span class=\"v\" data-k=\"memories\"></span> memories</b>",
    c: "INFORMATIONAL",
    why:
      "`#home-brand-line`. It renders as 'loro · 14 months · 7,500 memories' — the two " +
      "numbers are filled by `setSignals()` and the markup is the sentence's skeleton. " +
      "Nothing is asked; it is the composition saying what it is a picture of.",
  },
  {
    s: "· working now",
    c: "FRAGMENT",
    why: "`'· ' + N + ' working now'`, the small line under the specialist count. Never alone.",
  },
  {
    s: "tasks handled without you",
    c: "FRAGMENT",
    why: "A signal's label, rendered under its number by `sig()`. The number is the sentence.",
  },
  {
    s: "of your attention saved",
    c: "FRAGMENT",
    why: "The same shape: `'1,234 h'` above, this beneath it.",
  },
  {
    s: "an email thread",
    c: "FRAGMENT",
    why:
      "`SOURCE_WORD['email-thread']`, composed into the learning ticker — 'Ash learned from " +
      "an email thread · Finance → 3 new memories'. One noun out of a ten-entry map.",
  },
  {
    s: "· <i></i> → new memor",
    c: "FRAGMENT",
    why:
      "The ticker's own skeleton between its interpolations, caught by the scrape as the " +
      "literal run of text between `${}` holes. It is three fragments of one sentence, and " +
      "the sentence is the row above.",
  },
  {
    s: "the picture could not start",
    c: "NOT-RENDERED",
    why:
      "The last-resort value of `window.__loroFailed` when the thrown error carried no " +
      "message. `home.js`'s `settled()` reads it, rejects, and `degrade()` paints its own " +
      "sentence — so this string is a diagnostic the CEO never sees.",
  },

  {
    s:
      'button:not([disabled]), [href], input:not([disabled]), select:not([disabled]), ' +
      'textarea:not([disabled]), [tabindex]:not([tabindex="-1"])',
    c: "NOT-RENDERED",
    why:
      "`home.js`'s FOCUSABLE — the CSS selector the home screen uses to find the control a " +
      "desk sheet would have focused itself, had the screen let it. A selector, never prose.",
  },

  {
    s: "It has reached this Mac. Check that the six words on it are the six words below, then press They match.",
    c: "ACTIONABLE",
    control: "#phone-mac-match",
    why:
      "The phone card while a phone that redeemed the code waits for the press ON THIS MAC — " +
      "Sage's pairing review F1 (High), 2026-09-24: the phone's own confirmation was the only one " +
      "the Mac recorded, so a device that paired first with a code seen on a screen share could " +
      "confirm itself. The answer is now given here: They match (#phone-mac-match) activates the " +
      "phone, They do not match (#phone-mac-mismatch) runs the rejection teardown, and both are " +
      "on the card beside the six words. Until then the phone's key reaches nothing. ui/tests/" +
      "phone.js checks 9e and 9g press both and measure the sentence and the buttons in both themes.",
  },
  {
    s: "This Mac accepted it. Finish on your phone by pressing They match there too.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "the paired card's own name line above it, which names the phone that still has to answer",
    why:
      "The phone card after the press on this Mac and before the phone's own answer arrives " +
      "(Sage F1): the Mac's half is done, and the remaining act is on the phone the heading names. " +
      "The card polls until the phone answers, then says It is paired.",
  },
  {
    s: "This Mac accepted it. Waiting for your phone to finish.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "the paired card's own name line above it, which names the phone that has not used the pairing yet",
    why:
      "Sage's pair-v2 hypotheses review §2, 2026-09-24: both presses are in and the phone has not " +
      "made its first ordinary request yet (`PhoneStatus.completed === false`). The press on this " +
      "Mac is not evidence the phone heard it — a phone that lost the Mac throws its key away at " +
      "its deadline — so `It is paired` waits for the phone to use the pairing. Nothing is his to " +
      "do here: the remaining act is the phone's, which the card names; the card polls, and moves " +
      "to `It is paired` or to the stopped screen by itself. Forget this phone stays on the card. " +
      "ui/tests/phone.js check 9e reads the sentence.",
  },
  {
    s: "Someone used this phone's pairing code again after you paired it. If you did not expect that, press Forget this phone and pair again where nobody else can see this screen.",
    c: "ACTIONABLE",
    control: "#phone-forget",
    why:
      "Sage's spent-code alarm, the keep-it-and-warn half: a second correct use of the pairing " +
      "code AFTER the person confirmed the phone on this Mac. The phone is kept (he confirmed it), " +
      "and the card says what happened and names the control that undoes it, which is on the " +
      "same card. ui/tests/phone.js check 9h.",
  },

  // ---- settings-button.js — the universal settings button, CEO ruling §15 ----------------
  {
    s:
      "That was set when RichOS was started up, from outside this window, so it can't be " +
      "changed from in here. Whoever set RichOS up is the one who changes it.",
    c: "NEEDS-SOMEONE-ELSE",
    why:
      "The pinned-company row's `title`. He cannot change it and the sentence names who can, " +
      "which is the whole of this bucket's contract. It is also the row `affordances.js` " +
      "already drove by hand — 'a company pinned outside the window is stated, never offered " +
      "as a dead control' — with a comment saying the string inventory could not see it. It " +
      "can now, so the hand-written cover and the derived rule agree on the same sentence.",
  },
  {
    s:
      "Got it. The bug report starts from this exact screen, as it stands. Nothing leaves " +
      "this machine until you say so.",
    c: "INFORMATIONAL",
    why:
      "The 'Bust a bug' acknowledgement toast. What the button opens is not designed yet, and " +
      "a control that appears to do nothing is indistinguishable from a broken one — so it " +
      "says the one thing that IS decided. Nothing is asked of him; the second sentence is a " +
      "promise, not an instruction.",
  },
  {
    s: "Follow the system",
    c: "CONTROL",
    why:
      "The accessible name of the theme segment's middle option. §15 makes `system` something " +
      "he can pick and never the thing he gets without picking, which is why it is a control " +
      "and not a state.",
  },

  // ---- splash.js and splash-library.js — the opening curtain ----------------------------
  {
    s: "The Operating System for the AI-Enabled CEO",
    c: "INFORMATIONAL",
    why:
      "The only text on the opening curtain, at 18px — above §15's 16px floor for text meant " +
      "to be read. The curtain is `pointer-events: none` for its whole life and yields on the " +
      "first of three signals, so there is nothing on the surface to act on by construction.",
  },
  {
    s: "Splash screen #1: the ruled standard, the rule struck along its own ghost",
    c: "NOT-RENDERED",
    why:
      "A library entry's `name` field. `splash.js` reads `id`, `seconds` and `tokens` from an " +
      "entry and never `name` — it is there so a person opening `splash-library.js` can tell " +
      "the two approved compositions apart. Verified: `entry.name` appears nowhere in " +
      "splash.js.",
  },
  {
    s: "Splash screen #2: midnight suede, the strap sewn live in gold thread",
    c: "NOT-RENDERED",
    why: "The second entry's `name`, on the same footing as the first.",
  },
  {
    s: "not a fresh launch (",
    c: "NOT-RENDERED",
    why:
      "`state.declined`, which records WHY the curtain did not run. It is read by " +
      "`RichSplash.state()` for the suite and painted nowhere — the whole point of the branch " +
      "is that a crash-restart costs nothing at all, and printing an explanation would be a " +
      "cost. Verified: every use of `state.declined` in splash.js is a write.",
  },
  {
    s: "no usable variation in the library",
    c: "NOT-RENDERED",
    why: "The same field, for a missing, unparseable or wholly malformed library.",
  },
  {
    s: "the chosen variation would not render:",
    c: "NOT-RENDERED",
    why:
      "The same field again, after `build(entry)` threw. `removeSelf()` runs first, so the " +
      "launch is a normal one with nothing drawn and there is no curtain left to print on.",
  },

  // -------------------------------------------------------------------------------------
  // WHY HIS OWN LORO IS NOT THE PICTURE (`home_field_data`, 2026-09-06)
  //
  // Four reasons the home screen keeps drawing the demonstration. NOT ONE OF THEM REACHES
  // THE DOM, and that is the design rather than an oversight: the demonstration is what the
  // CEO asked to keep — *"The demo is definitely needed, initially, for the user"* — so a
  // launch that draws it has nothing to report. There is no failure to explain, no request
  // to make of him, and nothing for him to act on; the screen already carries the one
  // sentence that matters, which is the first-run banner.
  //
  // Two land on `RichHome.state.fieldOffer`, which the acceptance suite reads and the CEO
  // never sees. Two are `eprintln!` in the boot log, which is the operator's window and not
  // his — the same split `MemoryStatus::detail` already uses.
  // -------------------------------------------------------------------------------------
  {
    s: "the backend said nothing about a corpus",
    c: "NOT-RENDERED",
    why:
      "`home.js`'s own words for an answer that was not a positive `available: true` with a " +
      "dataset attached. Recorded on `state.fieldOffer.reason` for the acceptance suite; " +
      "nothing renders it, because the screen is drawing the demonstration and that is what " +
      "it is supposed to be doing.",
  },
  {
    s: "the corpus did not compile within",
    c: "NOT-RENDERED",
    why:
      "The head of `home.js`'s timeout sentence (it continues with the millisecond ceiling). " +
      "Same destination: `state.fieldOffer.reason`, read by the suite and by nobody else. A " +
      "timeout is not evidence of anything, so the demonstration stays and says nothing new.",
  },
  {
    s: "the corpus could not be read: {e}",
    c: "NOT-RENDERED",
    why:
      "`main.rs::home_field_data`, the census-probe failure, returned as `reason` on an " +
      "`available: false` answer and printed to the boot log beside it. Machine-facing: `{e}` " +
      "is a compiler's stderr line, which is not CEO copy — the same split `MemoryStatus` " +
      "makes between its `detail` and the surface's own sentence.",
  },
  {
    s: "the corpus could not be compiled: {e}",
    c: "NOT-RENDERED",
    why:
      "The same, for the arm where every topic failed to compile. Neither string is shown to " +
      "the CEO and neither asks anything of him; whoever set RichOS up reads them in the " +
      "boot log.",
  },
  // -------------------------------------------------------------------------------------
  // THE WAITING STATE (main.js "THE WAITING STATE", 2026-09-06)
  // -------------------------------------------------------------------------------------
  //
  // Eight strings, added because the first outside user of RichOS said a long turn "looks
  // like a crashed application" and the app had one 14px line and a 5px dot to answer him
  // with. Every one is a STATEMENT of something observed — none asks the CEO for anything,
  // and none can be made true or false by an act of his. `#stop` is visible for the whole
  // of every live turn (`syncComposerMode`), so a CEO who wants the turn back always has
  // the control; it is simply not what any of these sentences is about.
  //
  // Kept together at the end of the file, on purpose: `app/ui/tests/**` belongs to another
  // engineer this session, so this block is strictly additive and touches no existing row.
  {
    s: "Rich is working",
    c: "INFORMATIONAL",
    why:
      "The waiting band's headline for `rich://turn-status: working` once something has come " +
      "back from Rich — the ledger's own transition, read back out of the ledger before it is " +
      "emitted (`spine.rs` `turn_status_event`). A statement about a turn, with nothing in it " +
      "for him to do.",
  },
  {
    s: "Rich is thinking",
    c: "INFORMATIONAL",
    why:
      "The same band's headline, in the CEO's words (2026-10-17), until anything comes back " +
      "from Rich: `queued`, and `working` with no reply, step or worker row yet. Nothing to " +
      "act on — the turn moves itself on.",
  },
  {
    s: "Waiting to start",
    c: "INFORMATIONAL",
    why:
      "The conversation row's queued duration label: the message is recorded and work has " +
      "not begun. It reports; it does not ask.",
  },
  {
    s: "Rich is picking this back up",
    c: "INFORMATIONAL",
    why:
      "The headline for `rich://turn-status: recovering` — a turn whose lease died and is " +
      "being replayed. The replay is automatic (`spine.rs`), so there is nothing to press.",
  },
  {
    s: "Rich is letting go of this turn",
    c: "INFORMATIONAL",
    why:
      "The headline while a CEO stop is in flight, set from `stop_turn`'s durable answer " +
      "rather than an event (the same source `timeline.js`'s `stopping` row uses). He has " +
      "already acted; this is the acknowledgement of it.",
  },
  // REMOVED 2026-09-20: "Nothing has come back yet". The product no longer renders it, so the
  // row goes with it — part 1's exact set comparison is the thing that makes this registry a
  // record of the shipped product rather than of its history. What used to occupy this state
  // (zero content events on a turn watched from its start, under the quiet threshold) is now
  // an EMPTY detail, which is not a string and therefore has no row: Ray's `.20260920.1` walk
  // measured the sentence on the real window for 10.5-14.5 s on five healthy turns and named
  // it a report of absence sitting where the eye settles (defect 2 of
  // `docs/verification/2026-09-20-nightly-1.2.0-nightly.20260920.1-mac-to-phone-in-the-vm-audit.md`).
  // The silence is still named, past QUIET_AFTER_MS, by "Nothing new for" below.
  {
    s: "Nothing new for",
    c: "FRAGMENT",
    why:
      "Template hole: completed by a formatted duration (`Nothing new for 41s`). The whole " +
      "sentence is informational — it says how long it has been since the last event the " +
      "timeline accepted for this thread, which is true at every value it can take.",
  },
  {
    s: "Writing the reply",
    c: "INFORMATIONAL",
    why:
      "What `rich://message-started` / `message-delta` licenses and nothing more. `phase` is " +
      "`unknown` on every message this runtime emits (`live.rs`), so naming a kind of " +
      "writing would be inventing one.",
  },

  // ---- THE FIRST-RUN NOTICE (2026-09-06) ------------------------------------------------
  //
  // The visible half of the onboarding offer. Every sentence of the offer is ACTIONABLE and
  // every one of them names a control that is on screen beside it, because that is the whole
  // shape of this surface rather than a property it happens to have: the notice exists to put
  // a state the CEO can change next to the two things that change it.
  //
  // Two of its states are NEEDS-SOMEONE-ELSE and both name the party in their own words. The
  // `PARTY` regex gained `Whoever set RichOS up` on the same day for that reason — it already
  // carried both cases of "operator" and only one of this phrase.
  {
    s: "Let's get me up to speed.",
    c: "ACTIONABLE",
    control: "#first-run-start",
    fixture: "first-run-offer",
    why:
      "The headline of the first-run notice. It is a state he can change — that is the point " +
      "of it — and the control that changes it is in the same panel, two lines below.",
  },
  {
    s:
      "Give me a few quick details and I'll find out what I can about you and your business. " +
      "Then I'll come back with the questions only you can answer. You can stop and pick it up later.",
    c: "ACTIONABLE",
    control: "#first-run-start",
    fixture: "first-run-offer",
    why:
      "The offer itself. It says what he gives, what Rich does with it and that stopping " +
      "partway is fine — and it renders with the control that starts it.",
  },
  {
    s: "I'll stop offering onboarding. You can ask to start any time.",
    c: "ACTIONABLE",
    control: "#first-run-later",
    fixture: "first-run-offer",
    why:
      "What the second control DOES, stated beside it. The write is durable and a " +
      "two-syllable label cannot carry that and stay speakable, so the effect is in words " +
      "and the control it describes is the one it names.",
  },
  {
    s: "Let's do the onboarding.",
    c: "CONTROL",
    why:
      "TWO THINGS AT ONCE, so both are said here rather than forced into one bucket. It is " +
      "not a state of the app and never renders as one: it is the payload `#first-run-start` " +
      "sends through the ordinary `send()` path, and it renders as the CEO's own turn in the " +
      "conversation, because he did send it — he pressed a button whose label is exactly " +
      "this. Filed CONTROL as the closest honest bucket: it is an affordance's effect spelled " +
      "out, not a status that owes one.",
  },
  {
    s: "Left with you. Ask me any time and we'll go through it.",
    c: "INFORMATIONAL",
    why:
      "The receipt for a press that wrote something down, and there is genuinely nothing to " +
      "do about it — it names the way back rather than asking for one. It is not an " +
      "instruction: he has already given the answer this acknowledges, and nothing is waiting " +
      "on him. It is gone at the next launch, when the state is `declined` and the notice " +
      "renders nothing.",
  },
  {
    s: "I couldn't read your notes about this company.",
    c: "NEEDS-SOMEONE-ELSE",
    explainedBy: "I'm working without them and I won't guess at what they said. Whoever set RichOS up will need to look at that.",
    fixture: "first-run-unusable",
    why:
      "A file on disk that the app cannot use. Nothing the CEO can press fixes it, and the " +
      "notice deliberately draws no control in this state. The party is named by the sentence " +
      "directly beneath it, in the same panel, which is what `explainedBy` points at.",
  },
  {
    s:
      "I'm working without them and I won't guess at what they said. Whoever set RichOS up " +
      "will need to look at that.",
    c: "NEEDS-SOMEONE-ELSE",
    fixture: "first-run-unusable",
    why:
      "The consequence and the party, in one sentence. \"I won't guess\" is not decoration — " +
      "it is `UNUSABLE_BLOCK`'s own instruction to Rich, said on screen so the window and the " +
      "conversation make one claim rather than two.",
  },
  {
    s:
      "I couldn't write that down, so it isn't recorded and I'll ask again next time. I'd " +
      "rather say so than let you think it was settled. Whoever set RichOS up will need to " +
      "look at that.",
    c: "NEEDS-SOMEONE-ELSE",
    fixture: "first-run-decline-refused",
    why:
      "\"Not now\" could not be written. He can press it again and it may work, but what would " +
      "MAKE it work is somebody else's — so it is classified by the thing he cannot do, and " +
      "the offer is deliberately left open behind it. Closing the notice here would report " +
      "success over work that did not happen.",
  },
  { s: "Sending your message", c: "INFORMATIONAL", why: "The invoke is pending. This does not claim the backend has accepted the words." },
  { s: "Waiting for Rich to accept it", c: "INFORMATIONAL", why: "The local request has no authoritative queued event yet." },
  { s: "Your message is recorded.", c: "INFORMATIONAL", why: "The queued event follows the durable acceptance." },
  { s: "Rich is picking this back up.", c: "INFORMATIONAL", why: "A one-time announcement of an authoritative recovery transition." },
  { s: "Let's pick up onboarding where we stopped.", c: "CONTROL", why: "The explicit Resume acceptance sent through the ordinary message path." },
  { s: "Your onboarding is started.", c: "ACTIONABLE", control: "#first-run-start", fixture: "first-run-partial", why: "Saved partial answers have a Resume control in the same panel." },
  { s: "What you've shared is kept, so we can pick up where we stopped.", c: "ACTIONABLE", control: "#first-run-start", fixture: "first-run-partial", why: "Explains that resuming keeps what he already shared, beside the Resume control." },

  { s: "Missing onboarding scope", c: "NOT-RENDERED", why: "The standalone onboarding MCP process reports this on stderr when launched without its required scope argument. It is not displayed in the app." },
  { s: "Missing status scope", c: "NOT-RENDERED", why: "The same shape one file down: the standalone status MCP process (`--status-mcp`, the front desk's read) reports this on stderr when launched without its required scope argument. A child of the running app, so `activation.rs`'s parent-pid condition is false by construction and no alert is armed. It is not displayed in the app." },
  { s: "not a conversation factory", c: "NOT-RENDERED", why: "A literal in `src-tauri/src/turn_boundary_tests.rs`, which main.rs declares as `#[cfg(test)] mod turn_boundary_tests;`: a fake's refusal in a unit test, compiled into no build. The scrape excludes an INLINE `#[cfg(test)] mod … { }` but reads `src-tauri/src/` by directory, so it cannot see that a whole FILE is test-only; this row names that, and fails the suite the day the literal goes." },
  { s: "land the three branches", c: "NOT-RENDERED", why: "`HIS_TASK` in `src-tauri/src/turn_boundary_tests.rs` (`#[cfg(test)] mod turn_boundary_tests;` in main.rs): the words a unit test gives as his task, compiled into no build. Same scrape gap as `not a conversation factory`." },
  { s: "status tool server: {error}", c: "NOT-RENDERED", why: "The operator's `reason` in `~/Library/Logs/RichOS/startup.log` for a status-server failure, alongside `assignment tool server:` and `onboarding tool server:` beside it. It is the machinery half of that call and never reaches the window. The CEO-facing half beside it — the sentence about the helper that looks at work already running — is not in this inventory either, and neither are its two siblings: the Rust scrape does not reach a `startup_alert::cannot_start` argument, which is a pre-existing blind spot of the scrape rather than something this row covers." },
  { s: "The company changed. Please use the offer for the company now open.", c: "INFORMATIONAL", why: "An obsolete company-specific action was refused. The onboarding context guard refreshes the current offer and retains its controls." },
  {
    s: "Open a conversation first.",
    c: "ACTIONABLE",
    control: "#rail-new-thread, #nr-chats, #home-enter",
    fixture: null,
    why:
      "Send needs a conversation. The rail can start one. When a page covers the chat, " +
      "attachments.js check 8d exercises the same line on drop. Chats or the Home entry " +
      "button returns to the composer without staging a file behind that page.",
  },
  { s: "Waiting for its saved messages", c: "INFORMATIONAL", why: "The selected conversation has not finished loading." },
  { s: "No messages in this conversation yet.", c: "INFORMATIONAL", why: "An empty cached destination while its ordered activation is pending." },
  { s: "invalid P-256 private key encoding", c: "NOT-RENDERED", why: "Internal PhoneError::Crypto detail; phone commands map it through ceo_sentence before returning to the webview." },
  { s: "This conversation is still working. Press Stop to stop that work.", c: "ACTIONABLE", control: "#stop", fixture: "returning-conversation", why: "Returning to the working thread preserves its Stop while activation is queued." },
  { s: "I couldn't stop this conversation. Press Stop again.", c: "ACTIONABLE", control: "#stop", fixture: "returning-stop-failed", why: "A failed Stop remains retryable when returning to the working thread." },
  { s: "Stopping work in this conversation", c: "INFORMATIONAL", why: "A durable Stop receipt targets the selected working thread." },
  { s: "The previous conversation is still working. Press Stop to stop that work.", c: "ACTIONABLE", control: "#stop", fixture: "opening-conversation", why: "The previous live model keeps its actual Stop control while navigation waits for its lock." },
  { s: "I couldn't stop the previous conversation. Press Stop again.", c: "ACTIONABLE", control: "#stop", fixture: "opening-stop-failed", why: "A failed stop remains visible in the opening band beside the retryable Stop control." },

  { s: "Stopping work in the previous conversation", c: "INFORMATIONAL", why: "A durable Stop receipt disables repeat Stop while awaiting its terminal event." },

  // Shipped repository, account and saved-work surfaces.
  {
    "s": "<div class=\"overlay-panel overlay-panel--compact\"> <h2 id=\"repositories-title\" class=\"overlay-title\">Connected project folders (repositories)</h2> <p class=\"overlay-note\">Connect a project folder as this company’s home for Rich. Connecting it does not move or change its existing files.</p> <p class=\"overlay-note repository-guidance\">One folder per company is usually enough. But in rare cases additional folders might be needed. Ask Rich if you’re unsure.</p> <label class=\"entity-add-label\" for=\"repository-company\">Company</label> <select id=\"repository-company\" class=\"entity-add-input\"></select> <ul id=\"repository-list\"></ul> <label class=\"entity-add-label\" for=\"repository-folder\">Project folder location</label> <input id=\"repository-folder\" class=\"entity-add-input\" type=\"text\" placeholder=\"Click and select folder\" autocomplete=\"off\" spellcheck=\"false\"> <p id=\"repository-message\" class=\"overlay-note\" role=\"status\"></p> <div class=\"desk-card-actions\"><button id=\"repository-connect\" class=\"desk-btn desk-btn--confirm\" type=\"button\">Connect folder</button> <button id=\"repository-close\" class=\"desk-btn\" type=\"button\">Close</button></div></div>",
    "c": "FRAGMENT",
    "why": "Composite HTML for the repository connection dialog. Its interactive controls and visible wording are exercised by the dedicated browser suite; this literal is parsed as markup rather than rendered as one sentence."
  },
  // ---------------------------------------------------------------------------------------
  // THE QUIT QUESTION — the background-work spec §2.5/§2.5a, and the CEO's row 5.
  //
  // Closing the window no longer quits, so this sheet is what he meets when he chooses Quit
  // with work running. By the time any of it renders the exit has ALREADY been prevented,
  // which is why "Keep working" changes nothing at all and is the focused answer.
  // ---------------------------------------------------------------------------------------
  {
    "s": "<div class=\"overlay-panel overlay-panel--compact\"> <h2 id=\"quit-question-title\" class=\"overlay-title\">Quit while work is running?</h2> <p id=\"quit-question-say\" class=\"overlay-note\"></p> <div class=\"desk-card-actions\"> <button id=\"quit-question-stay\" class=\"desk-btn\" type=\"button\">Keep working</button> <button id=\"quit-question-quit\" class=\"desk-btn desk-btn--confirm\" type=\"button\">Quit and stop the work</button> </div> </div>",
    "c": "FRAGMENT",
    "why": "Composite HTML for the quit question. Its interactive controls and visible wording are exercised by the dedicated browser suite (ui/tests/quit-question.js), in both themes; this literal is parsed as markup rather than rendered as one sentence."
  },
  {
    "s": "Quit and stop the work",
    "c": "CONTROL",
    "why": "The destructive answer on the quit question, named for what it does rather than OK - it is the one control in this app that ends running background work on purpose. Its words are the shell's (lifecycle.rs's QUIT_AND_STOP), so what the button says and what the process does cannot drift apart. It is never the focused control."
  },
  {
    "s": "Something is still running in the background.",
    "c": "ACTIONABLE",
    "why": "The quit question's fallback sentence, used only if the shell's own wording did not arrive with the event. He is being asked to choose, and both answers are on the same sheet: Keep working (the focused, safe one) and Quit and stop the work.",
    "control": "#quit-question-stay"
  },
  {
    "s": "That could not be done:",
    "c": "FRAGMENT",
    "why": "The prefix of a refusal on the quit question, with the backend's own reason appended. It never renders alone, and it is said rather than swallowed: he pressed something, and a sheet that silently did nothing would be worse than a refusal he can read."
  },
  {
    "s": "Account connection could not be verified. Try again.",
    "c": "ACTIONABLE",
    "why": "The failed account check offers the same sign-in button for another attempt.",
    "control": "#provider-connect",
    "fixture": "provider-poll-error"
  },
  {
    "s": "Add a company before connecting a folder.",
    "c": "ACTIONABLE",
    "why": "Close the connected folders sheet to reach company creation in the main company picker; a folder cannot be connected until a company exists.",
    "control": "#repository-close"
  },
  {
    "s": "Checking this folder…",
    "c": "INFORMATIONAL",
    "why": "The native folder check, and Git set-up where the folder has none, is in progress."
  },
  {
    "s": "Checking your account connection.",
    "c": "INFORMATIONAL",
    "why": "Account status is being loaded."
  },
  {
    "s": "Choose a company",
    "c": "CONTROL",
    "why": "The unselected option asks for an explicit company choice."
  },
  {
    "s": "Click and select folder",
    "c": "CONTROL",
    "why": "The placeholder of every folder field (CEO feedback 2026-10-06, items 2c/2d and 2026-10-06_03). It names the field's own action: a click opens the system folder chooser through main.js's shared attachFolderPicker; a typed path still works."
  },
  {
    "s": "Choose a project folder",
    "c": "CONTROL",
    "why": "The title of the system folder chooser opened from the connected folders sheet's folder field (pick_folder). It names what the chooser is for; the chooser's own Open and Cancel are the controls."
  },
  {
    "s": "Choose the company's folder",
    "c": "CONTROL",
    "why": "The title of the system folder chooser opened from the first-run company sheet's folder field (pick_folder). It names what the chooser is for; the chooser's own Open and Cancel are the controls."
  },
  {
    "s": "Connected folders (repositories)",
    "c": "CONTROL",
    "why": "The settings menu row that opens the connected folders sheet (CEO feedback 2026-10-06, item 2a: it replaced Connected repositories). A row he presses, not a state."
  },
  {
    "s": "Folder connected. Git was set up to track its files.",
    "c": "INFORMATIONAL",
    "why": "Confirms a connection that also set up Git, because every connected folder gets Git tracking (CEO, 2026-10-06): the folder had none, so its files became the first commit. Nothing was pushed and nothing is left to do."
  },
  {
    "s": "Already connected to",
    "c": "FRAGMENT",
    "why": "Head of the shared-folder notice on the connected folders sheet (plan item 11, round 36 screen 2), completed by the company names that already have the folder. The button beside it, Connect to <company> too, is the action."
  },
  {
    "s": "Connect it here too and Rich can work in it from",
    "c": "FRAGMENT",
    "why": "First part of the shared-folder notice's second sentence (round 36 screen 2), completed by the company names around 'chats as well as'."
  },
  {
    "s": "chats as well as",
    "c": "FRAGMENT",
    "why": "Middle of the shared-folder notice's second sentence (round 36 screen 2), between the two company names."
  },
  {
    "s": "Nothing in the folder moves and each company keeps its own chats and notes.",
    "c": "INFORMATIONAL",
    "why": "Third sentence of the shared-folder notice (round 36 screen 2): says what does not change when a folder is in two companies. Nothing is left to do."
  },
  {
    "s": "Folder connected. It is now in",
    "c": "FRAGMENT",
    "why": "Confirmation after a folder is connected to a second company (plan item 11), completed by the company names. Nothing is left to do."
  },
  {
    "s": "No project folders connected yet.",
    "c": "ACTIONABLE",
    "why": "The empty state of the connected folders sheet (CEO copy, 2026-10-06, item 2d). The company selector begins the connection flow; repositories.js checks selection, folder entry and connection.",
    "control": "#repository-company",
    "fixture": "repository-empty"
  },

  {
    "s": "Saved work is unavailable:",
    "c": "FRAGMENT",
    "why": "Prefix joined to the native error describing why saved receipts cannot be read."
  },
  {
    "s": "Sign-in could not be canceled. Try again.",
    "c": "ACTIONABLE",
    "why": "Cancellation remains available while the provider is still connecting.",
    "control": "#provider-cancel",
    "fixture": "provider-cancel-error"
  },
  {
    "s": "Sign-in could not start. Try again.",
    "c": "ACTIONABLE",
    "why": "A failed sign-in start re-enables the initiating button.",
    "control": "#provider-connect",
    "fixture": "provider-start-error"
  },
  {
    "s": "The software is installed.",
    "c": "INFORMATIONAL",
    "why": "Confirms software installation separately from the account sign-in that follows.",
    "fixture": "setup-finished"
  },
  {
    "s": "This conversation has no company binding.",
    "c": "INFORMATIONAL",
    "why": "Explains why a saved-work query cannot select a company."
  },  {
    "s": "Work status is changing. Please try again.",
    "c": "ACTIONABLE",
    "why": "Reopening the saved-work disclosure retries the same native status request after the concurrent update.",
    "control": ".drill-chip"
  },
  {
    "s": "Worker state is not settled.",
    "c": "INFORMATIONAL",
    "why": "The native stop/exit fence reports an unsettled worker observation."
  },
  {
    "s": "You need your own Anthropic account and an Ultra subscription there. You can sign in through your browser after setup; I never see your password. If you don't already have that subscription, sign up there first and pick the Ultra tier.",
    "c": "INFORMATIONAL",
    "why": "Explains the separate account requirement before installation; the subsequent account sheet supplies the sign-in control.",
    "fixture": "setup-missing-both"
  },
  {
    "s": "sign up there first and pick the Ultra tier",
    "c": "CONTROL",
    "why": "The underlined pricing link inside the setup sheet's account sentence (`#setup-account a`, main.js renderSetupAccountNote). It is itself the control: a click opens claude.com/pricing through the `open_external` allowlist key."
  },
  {
    "s": "Your Anthropic account",
    "c": "CONTROL",
    "why": "The heading naming the account connection dialog."
  },
  {
    "s": "button, input, select",
    "c": "NOT-RENDERED",
    "why": "A CSS selector used to trap keyboard focus, never displayed as prose."
  },
  {
    "s": "older team shown here. Ask Rich about any of them.",
    "c": "ACTIONABLE",
    "why": "The limit on older team jobs shown directs the user to the normal message composer for any of them (hunt 57, finding 11: plain words, no 'saved records').",
    "control": "#input"
  },
  // -------------------------------------------------------------------------------------
  // GETTING THE SPEECH MODEL (2026-09-17)
  //
  // `.github/README.md` said "Voice does not work yet … Speech needs a model this build does
  // not download for you." It downloads it now, and these are every sentence that says so.
  //
  // THE SHAPE OF THE WHOLE BLOCK IS ONE RULE: a state RichOS can close by downloading
  // something is ACTIONABLE and names the control that starts or restarts the download; a gap
  // RichOS cannot close is NEEDS-SOMEONE-ELSE and names the party. Nothing here is
  // INFORMATIONAL unless there is genuinely nothing to press — the two progress lines and the
  // browser preview's refusal are the only three that qualify.
  // -------------------------------------------------------------------------------------
  {
    "s": "I can hear you once I download my speech model. It's",
    "c": "ACTIONABLE",
    "control": "#voice-model-get",
    "fixture": "voice-model-offer",
    "why":
      "THE OFFER, and the head of the sentence the size is appended to. He presses  because he " +
      "wants to talk; this is the honest answer and the button under it is the whole of what he " +
      "has to do. The size is never typed in the UI — it arrives from model-costs.json via Rust.",
  },
  {
    "s": "and it's a one-time download.",
    "c": "FRAGMENT",
    "why": "Tail of the offer sentence above, after the size label is spliced in.",
  },
  {
    "s": "Right now this disk has",
    "c": "FRAGMENT",
    "why":
      "Opens the short-disk clause of the same offer sentence. The button STAYS in that case: " +
      "free space is something he can change while the sentence is on screen, and the download " +
      "re-reads the disk when pressed, so removing the control would leave him a state he can " +
      "fix and nothing to press once he has.",
  },
  {
    "s": "free and it needs about",
    "c": "FRAGMENT",
    "why": "Middle of the same short-disk clause, between the free figure and the needed one.",
  },
  {
    "s": "an unknown amount",
    "c": "FRAGMENT",
    "why":
      "What a size reads as when the platform declined to report free space. Deliberately not a " +
      "refusal: unknown free space is not 'no room', so the offer still stands.",
  },
  {
    "s": "Part of it is already here, so this picks up where it left off.",
    "c": "FRAGMENT",
    "why":
      "Appended to the offer when a .part file survives an earlier attempt. It is the resume " +
      "promise the fetch layer actually keeps, not reassurance.",
  },
  {
    "s": "Getting my speech model ready…",
    "c": "INFORMATIONAL",
    "why":
      "The instant between the press and the first byte. Nothing to do, and the Stop control is " +
      "on the same row for the moment there is.",
  },
  {
    "s": "Downloading my speech model:",
    "c": "FRAGMENT",
    "why": "Head of the progress line; the percentage and the total are appended per event.",
  },
  {
    "s": "Checking my speech model is the one I expected…",
    "c": "INFORMATIONAL",
    "why":
      "The verification pass: the transfer is done and the sha256 is being taken, which costs " +
      "about a second per 500 MB. Its own sentence because a bar frozen at 100% under the " +
      "download's words is where somebody decides the app has hung. Nothing to do; Stop is " +
      "disabled here because there is no longer a transfer to stop.",
  },
  {
    "s": "My ears are installed. Start listening whenever you're ready.",
    "c": "ACTIONABLE",
    "control": "#voice-model-listen",
    "fixture": "voice-model-installed",
    "why":
      "The finish. The microphone is NOT opened for him: he pressed  minutes and half a " +
      "gigabyte ago, and acting on that consent now would be acting on consent that has gone " +
      "stale. One press, with the sentence in front of him.",
  },
  {
    "s": "I couldn't set up my hearing just now. Ask me again in a moment.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "The fallback sentence for a failed event that carried no message of its own. No fixture: " +
      "every real failure path supplies its own sentence (Finding::ceo_message), so driving this " +
      "one would mean faking an event the backend does not emit — and the registry would then be " +
      "vouching for a fixture rather than for the product.",
  },
  {
    "s": "Downloading my speech model needs the desktop app. Here in the preview, type to me.",
    "c": "INFORMATIONAL",
    "why":
      "Browser-preview only: reachable solely when Bridge.isMock, exactly like the voice-mode " +
      "line above it. Never renders in the shipped app, and the composer it points at is on screen.",
  },
  {
    "s": "I've stopped the download. What arrived is saved, so asking me again picks up where it left off rather than starting over.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "fixture": "voice-model-failed",
    "why":
      "HE stopped it, so this is not a failure and must not wear one — but it renders in the " +
      "failed row, and it says what it cost him (nothing) and what happens next. The control is " +
      "there because the sentence invites him back.",
  },
  {
    "s": "There isn't enough room on this disk for my speech model: it needs about {} free and there's {}. Free up some space and ask me again. Nothing was downloaded.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "Rust format string; the two holes are sizes. Refused BEFORE a byte is requested, because " +
      "finding out at 95% of 487.6 MB is the worst possible moment. 'Ask me again' is answered " +
      "by the retry control, which re-reads the disk.",
  },
  {
    "s": "The network sent me a sign-in page instead of my speech model. That's what hotel, airport and conference wifi does. Sign in to the network, then ask me again. Nothing was installed.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "The captive portal, named as a captive portal. THIS ROW IS WHY `worth_asking_again` EXISTS " +
      "SEPARATELY FROM `retryable`: the automatic loop must not retry a portal (it would fetch " +
      "the same login page) and the CEO absolutely must be able to, once he has signed in. One " +
      "flag for both questions put this instruction on screen with no button under it.",
  },
  {
    "s": "The server sent back an error instead of my speech model. Ask me again in a moment. Nothing was installed.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why": "An HTTP error or a plain-text body where a model was expected. Transient; asking again is the move.",
  },
  {
    "s": "What came back isn't my speech model, so I didn't install it. Ask me again when you're on a network you trust.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "An archive, a non-GGML body, or a file longer than the pin. Shared by three failure kinds " +
      "because they are one event to him: those were not the bytes we meant.",
  },
  {
    "s": "What arrived isn't the speech model I was expecting, so I threw it away rather than listen to you through it. Ask me again when you're on a network you trust.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "The sha256 mismatch — right size, right magic, wrong bytes, which is the case the pin " +
      "table exists for. Deleted rather than quarantined. Never retried automatically, and still " +
      "his to ask for again on a network he trusts.",
  },
  {
    "s": "The download stopped partway. I kept what arrived, so asking me again picks up where it left off rather than starting over.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why": "A truncated transfer with a usable prefix. The resume is real: the next attempt sends a Range header.",
  },
  {
    "s": "The download stopped before anything useful arrived. Ask me again when the connection is steadier.",
    "c": "ACTIONABLE",
    "control": "#voice-model-retry",
    "why":
      "A transfer that died with nothing worth keeping, or with a prefix that was not a model " +
      "prefix. Nothing is kept, and it says so rather than promising a resume it cannot perform.",
  },
  {
    "s": "I don't have a speech model on this machine yet.",
    "c": "INFORMATIONAL",
    "why":
      "Failure::Absent's sentence. Reached only if the finished file vanishes between the last " +
      "write and the hash — a statement of fact with no instruction in it, and not a state he " +
      "caused or can act on differently from the retry the row beside it already offers.",
  },
  {
    "s": "I can't set up my hearing on this machine. Whoever set RichOS up adds that. I can still read what you type.",
    "c": "NEEDS-SOMEONE-ELSE",
    "why":
      "No decoder, or weights that are not the pinned weights. RichOS fetches pinned MODELS; " +
      "whisper-cli is not pinned and cannot be, because a Homebrew binary's sha256 is a property " +
      "of an arch and a bottle revision (model-pins.json says so). So there is nothing to offer " +
      "and the sentence names who can do it instead.",
  },
  {
    "s": "I can't prove the speech model this machine needs is the genuine one, so I won't download it . Whoever set RichOS up can put that right. I can still read what you type.",
    "c": "NEEDS-SOMEONE-ELSE",
    "why":
      "The resolver asked for a model with no row in model-pins.json. RichOS will not download " +
      "what it cannot verify, and adding a pin is a commit — so it is somebody else's move, not his.",
  },
  {
    "s": "I can't tell where to put my speech model on this machine. Whoever set RichOS up can put that right. I can still read what you type.",
    "c": "NEEDS-SOMEONE-ELSE",
    "why":
      "HOME is unset, which no double-click produces. A machine somebody configured, so the " +
      "sentence names that somebody.",
  },
  {
    "s": "I don't have a way to check that this speech model is genuine, so I won't install it. Whoever set RichOS up can put that right. I can still read what you type.",
    "c": "NEEDS-SOMEONE-ELSE",
    "why":
      "Failure::Unpinned's own sentence. It used to share the 'ask me again on a network you " +
      "trust' line, and no network has anything to do with it — a pin table is a source file. " +
      "Split out precisely so it does not invite him back to a refusal that cannot change.",
  },
  {
    "s": "Download my speech model",
    "c": "CONTROL",
    "why": "The offer row's button. Survives being spoken aloud on its own, which every option in this app must.",
  },
  {
    "s": "Stop the download",
    "c": "CONTROL",
    "why": "The in-flight row's button. Stops the transfer and keeps the prefix.",
  },
  {
    "s": "Try the download again",
    "c": "CONTROL",
    "why": "The failed row's button, shown only when the backend says asking again could help.",
  },
  // -------------------------------------------------------------------------------------
  // BACKGROUND WORK — the assignment surface (the background-work spec, revision 5, in the
  // private richos-hq record; §1, §4.2 and §0 row 7), as the CEO's ruling §52 leaves it.
  //
  // WHAT §52 CHANGED HERE (2026-09-18): *"There's nothing that ever not lands on its own
  // here in the terminal … So, yes, always land on its own."* Both rows below used to open
  // with "Ready for you to approve", because the one thing that could stop a background job
  // was the step that would change his repository. A job lands on its own now, so `blocked`
  // means a decision of his is outstanding on SOME step — and the row no longer claims his
  // repository is untouched, because a job may reach such a step after landing something.
  //
  // Saved work is read from Stu's existing reports.
  {
    "s": "What you have asked for",
    "c": "INFORMATIONAL",
    "why":
      "The assignments block's heading in the saved-work pane. It labels the list below it " +
      "and asks nothing of him.",
  },
  {
    "s": "Written down. Nothing has been prepared yet.",
    "c": "INFORMATIONAL",
    "why":
      "The registered state. The assignment is on disk and the work lease picks it up at the " +
      "turn boundary without him doing anything, so there is nothing here for him to act on.",
  },
  {
    "s": "Getting ready to start.",
    "c": "INFORMATIONAL",
    "why": "The preparing state: the work lease is inside the spawn preparer. Nothing is asked of him.",
  },

  {
    "s": "Waiting for your decision. Ask Rich to continue it when you are ready.",
    "c": "ACTIONABLE",
    "why":
      "The same stop, with no question left on the desk — the queue lives in the running " +
      "process, so an assignment that stopped at his decision before a relaunch has nothing " +
      "to press. Recovery is §6 and is not built, so this sentence names the path that does " +
      "exist: asking Rich to continue it, through the composer.",
    "control": "#input",
  },
  {
    "s": "Waiting for the screen to unlock. I'll carry on the moment it's back.",
    "c": "INFORMATIONAL",
    "why":
      "The CEO's ruling §56 (2026-09-18): a background job that needs the Mac's screen, found " +
      "on a locked screen, waits for the unlock and carries on by itself. It is the one " +
      "waiting sentence in the assignment rows that is NOT waiting on him — it is waiting on " +
      "the Mac — so it correctly names no control and there is no control that could exist " +
      "for it. Classifying it ACTIONABLE would be a claim that something on his screen " +
      "resolves it; pointing him at his own lock screen would be the nag §56 was given to " +
      "avoid. He unlocks his Mac when he unlocks his Mac, and the app says nothing about it " +
      "and asks nothing of him. The state resolves itself with no press anywhere, which is " +
      "exactly what INFORMATIONAL is for.",
  },

  {
    "s": "waiting for you",
    "c": "FRAGMENT",
    "why": "The work chip counts jobs Stu reports blocked. Opening it shows the existing saved-work pane; tool approval controls do not exist.",
  },
  {
    "s": "waiting for the screen",
    "c": "FRAGMENT",
    "why":
      "The tail of the work chip's own count for CEO §56's state — '1 assignment waiting for " +
      "the screen' — classified beside `waiting for you` directly above it and for the same " +
      "reason: it never renders alone, and the count IS the affordance, because the chip is " +
      "the only way to open the pane the assignments live in. It is deliberately NOT the same " +
      "words as `waiting for you`: `AssignmentState::waits_for_the_world` is not " +
      "`awaits_his_word`, the wait clears itself when the Mac is unlocked, and telling him a " +
      "self-resolving wait is his to act on is the nag §56 was given to avoid. Before it had a " +
      "count of its own, an assignment in that state as his only open work left the chip empty " +
      "and hidden — no chip, no pane, no way to see the work (esc-20260918T114550Z-64ae379a).",
  },
  {
    "s": "waiting to start",
    "c": "FRAGMENT",
    "why":
      "The tail of the work chip's own count for work held until a sign-in or the work " +
      "connection comes back — '2 assignments waiting to start' (nightly 48's walk, D26) — " +
      "classified beside `waiting for the screen` above and for the same reason: it never " +
      "renders alone, and the count IS the affordance, the chip opening the pane the " +
      "assignments live in. The hold's own notice says what ends it.",
  },

  {
    "s": "Stopped before it finished. Ask Rich what it needs.",
    "c": "ACTIONABLE",
    "why":
      "A job that did not finish. Its own recorded reason is appended beside this sentence — " +
      "and since the CEO's ruling §52 that includes a FAILED LAND: the reviewer asked for " +
      "changes, the land did not go through, or the work landed and the assignment was never " +
      "closed. The reason is read off the land record the engine wrote, never softened, and " +
      "continuing or abandoning it is a decision he makes through the composer.",
    "control": "#input",
  },
  {
    "s": "Its state could not be read.",
    "c": "INFORMATIONAL",
    "why":
      "A record written by a newer RichOS, or a state this build does not know. It is the " +
      "honest 'I cannot tell' — it never reads as finished, and there is nothing he can do " +
      "about a record this build cannot parse.",
  },

  // -------------------------------------------------------------------------------------
  // A QUESTION HE ASKED, rather than work he asked for — the CEO's ruling §58, 2026-09-18
  // -------------------------------------------------------------------------------------
  //
  // *"The answer arrives on the timeline as an answer, never as 'done'."* The eight rows
  // below are the same three surfaces as the work rows above, said about a question: the
  // saved-work pane's six states (`work-summary.js`'s `QUESTION_STATES`) and the timeline
  // timer's two accessible descriptions (`timeline.js`'s `questionRow`).
  //
  // WHY A SECOND SET AT ALL, rather than reusing the work sentences. Two of them would have
  // been outright wrong about a question: "Getting a workspace ready." describes something
  // done for work and nothing he needs to hear about a question of his, and "Finished." is
  // the one framing §58 names and refuses. The other four would merely have read like
  // machinery. The kind is on the record (`assignment.rs`'s `AssignmentKind`), so the pane
  // does not have to guess which set to use.
  //
  // CONTRAST is unchanged by any of them: every sentence here renders in the same
  // `.overlay-note` on `--card` as the work rows above (5.78:1 dark, 6.38:1 light at 16px,
  // measured by `background-work.js`), and the two timer descriptions are the row's
  // `aria-label` and `title` — read on focus and on hover, never painted as text.
  {
    "s": "Written down. Rich hasn't started looking yet.",
    "c": "INFORMATIONAL",
    "why":
      "A question of his, written down, before the back end has been asked. It covers BOTH " +
      "`registered` and `preparing`, which are two sentences for work and one here: the " +
      "workspace the preparing state describes is a thing done for work, and telling him " +
      "about it would be describing machinery in answer to a question he asked.",
  },
  {
    "s": "Rich is looking into this.",
    "c": "INFORMATIONAL",
    "why":
      "The running state for a question. The row carries its own Stop control, but the state " +
      "asks nothing of him: the answer arrives on the conversation when it arrives.",
  },

  {
    "s": "Waiting for your decision. Ask Rich to continue when you are ready.",
    "c": "ACTIONABLE",
    "why":
      "The same stop with no question left on the desk — the queue lives in the running " +
      "process, so a question that stopped at his decision before a relaunch has nothing to " +
      "press. The path that does exist is asking Rich, through the composer.",
    "control": "#input",
  },
  {
    "s": "Waiting for the screen to unlock. Rich will carry on the moment it's back.",
    "c": "INFORMATIONAL",
    "why":
      "§56's state in a question's words, and it arrived because the §58 slice rebased onto " +
      "§56's: without a row here a question waiting on the screen falls through to 'Its state " +
      "could not be read.' It names no control for the same reason the work version does not — " +
      "it is waiting on the Mac, it resolves itself, and the app never tells him to go and " +
      "unlock anything.",
  },
  {
    "s": "Answered: it's in your conversation.",
    "c": "INFORMATIONAL",
    "why":
      "**The row §58 exists for on this surface.** A question that has been answered is not " +
      "'Finished.' — the answer itself is on the timeline, said as an answer, which is where " +
      "he reads it. This sentence says where it went and asks nothing. It deliberately does " +
      "NOT repeat the answer: the pane would then be a second copy of it, able to disagree.",
  },
  {
    "s": "Rich couldn't get you an answer. Ask him again and he'll try it a different way.",
    "c": "ACTIONABLE",
    "why":
      "A question that got no answer — the back end never answered, or the connection failed. " +
      "It is said as that rather than as a job that 'stopped before it finished', which would " +
      "invite the wrong question about something that was never half-answered. Asking again " +
      "is the thing to do and the composer is where he does it.",
    "control": "#input",
  },
  {
    "s": "Rich is checking this for you. You'll get the answer here.",
    "c": "INFORMATIONAL",
    "why":
      "The accessible description of the 'Checking for {duration}' timer beside his reply " +
      "(§6.4: the timer's live updates are not announced every second, and this name is read " +
      "on focus). It claims only what is known — the question is with the other Rich and " +
      "nothing is finished — and names where the answer will appear. Nothing to act on: he " +
      "has already been told it is being checked.",
  },
  {
    "s": "Rich is looking into this for you. You'll get the answer here.",
    "c": "INFORMATIONAL",
    "why":
      "The same, for 'Investigating for {duration}' — either because he was told 'I'll " +
      "investigate.' or because a check has been running for a minute and flipped its own " +
      "label (§58: *\"a check still running at one minute flips its label to 'investigating' " +
      "on its own\"*).",
  },
  {
    "s": "Your assignments are unavailable:",
    "c": "FRAGMENT",
    "why":
      "Prefix joined to the backend's own reason, exactly as 'Saved work is unavailable:' " +
      "above it. The sentence he reads is the join.",
  },
  {
    "s": "Your assignments are changing. They will refresh in a moment.",
    "c": "INFORMATIONAL",
    "why":
      "The spine's lock is held for the length of a turn, so this read is deferred. The " +
      "surface re-reads every three seconds, which is why this does NOT tell him to try " +
      "again: an instruction over a state that resolves itself is the thing this rule exists " +
      "to catch.",
  },
  {
    "s": "Missing assignment scope",
    "c": "NOT-RENDERED",
    "why":
      "The diagnostic first argument to `startup_alert::cannot_start` in the " +
      "`--assignments-mcp` child, which reaches stderr and the startup log. The sentence a " +
      "person reads for the same failure is the second argument beside it.",
  },
  {
    "s": "assignment tool server: {error}",
    "c": "NOT-RENDERED",
    "why":
      "The same diagnostic argument, with the child's own error interpolated. A child of the " +
      "running app can never arm the alert — `activation.rs`'s parent-pid condition is false " +
      "by construction — so this is operator log text and nothing else.",
  },
  {
    "s": "stopped on request",
    "c": "NOT-RENDERED",
    "why":
      "An engineer's detail passed to PartFile::interrupted. It reaches Finding::describe on " +
      "stderr and never Finding::ceo_message, so it cannot appear on his screen. What he reads " +
      "for the same event is the STOPPED_BY_REQUEST sentence above.",
  },
  {
    s: "That folder is there and I couldn't use it. Everything else works as it does now: our conversations are kept somewhere else and are untouched and there's nothing for you to fix.",
    c: "INFORMATIONAL",
    why:
      "`MemoryStatus.state === \"unusable\"`, reached from the settings menu's `Memory folder` " +
      "row (audit-7 row 13). NOT actionable and NOT needs-someone-else, and both halves of that " +
      "are deliberate. He cannot clear it — the corpus resolved and something refused, and " +
      "`MemoryStatus.detail` carries the machine-facing half which never reaches this screen by " +
      "that field's own contract. And it names no party, for the same reason MEMORY_NO_READER " +
      "stopped naming one on 2026-09-04: on a customer's Mac the person who set RichOS up IS " +
      "him, so pointing him at a third party who does not exist is worse than saying nothing. " +
      "It says what is off, what is still on, and that nothing is required of him — the three " +
      "things that shape is for. Provisioning is not offered, because a corpus already exists.",
  },
  {
    s: "I couldn't read where your memory is kept just now. Nothing has changed.",
    c: "INFORMATIONAL",
    why:
      "`memory_status` itself would not answer when he pressed the `Memory folder` row. Nothing " +
      "was attempted and nothing was changed, and the row is still there to press again — so " +
      "this is a statement rather than a request, and it deliberately offers no control: a " +
      "`Try again` button here would be a second name for the row he just used.",
  },

  // -------------------------------------------------------------------------------------
  // THE PHONE CHANNEL (2026-09-18) — `ui/phone.js`, `ui/qr.js` and `src-tauri/src/phone/`.
  //
  // THIRTY OF THESE ROWS EXIST BECAUSE THIS GATE CHANGED THE PRODUCT. The pairing command
  // handed `PhoneError::to_string()` straight to the screen, so thirty internal sentences —
  // `add-generic-password for tls-leaf-key exited 51` — arrived here as user-visible states.
  // The honest answer was not to classify them as product copy. It was to stop showing them:
  // `PhoneError::ceo_sentence` now gives him one sentence he can read, the detail goes to the
  // log, and the rows below say NOT-RENDERED and mean it.
  // -------------------------------------------------------------------------------------
  {
    "s": "This code lasts",
    "c": "FRAGMENT",
    "why": "The first half of the countdown sentence — the seconds and the full stop are appended at run time. It never renders on its own."
  },
  // ---- phone.js — round 49's paired card (CEO 2026-10-31, "round-49/index.html: OK") ----------
  // The phone web page is retired, so the card names the RichConnect app on both phones and
  // nothing else. ui/tests/phone.js check 9d drives all four states for iPhone and Android.
  {
    "s": "It is paired. Open RichConnect on it and keep talking.",
    "c": "NEEDS-SOMEONE-ELSE",
    "explainedBy": "the paired card's own name line above it, which names the phone that answered",
    "why": "Round 49's Ready and Notifications not on states: the pairing is finished and the next act is on the phone, in RichConnect, which the sentence names. The Mac's own controls here are Forget this phone and Close."
  },
  {
    "s": "It can reach you with a notification when Rich has something for you. You can switch that off in RichConnect on the phone, under <strong>Settings</strong>.",
    "c": "NEEDS-SOMEONE-ELSE",
    "explainedBy": "the paired card's own name line above it, which names the phone that holds the switch",
    "why": "Round 49's Ready: the paired phone signed up for notifications in RichConnect (PhoneStatus.notifications_on). Nothing to do; the one way to change it is on the phone, and the sentence names where."
  },
  {
    "s": "It cannot send you notifications yet. In RichConnect on the phone, open <strong>Settings</strong> and switch on <strong>Notify me when Rich replies</strong>, then allow notifications when the phone asks.",
    "c": "NEEDS-SOMEONE-ELSE",
    "explainedBy": "the paired card's own name line above it, which names the phone that holds the switch",
    "why": "Round 49's Notifications not on: the errand is on the phone, in the RichConnect app's own control names, which are the same on iPhone and Android (Overlays.swift and Sheets.kt). It replaces the Safari and Chrome sentences, which named a retired web page, and the iPhone line that called the app the RichOS iPhone app."
  },
  {
    "s": "Its pairing is saved. RichOS is trying to restore the connection.",
    "c": "INFORMATIONAL",
    "why": "Round 49's Not reachable: this Mac's listener is down and the recovery monitor retries it without replacing the phone's identity. It claims only what the Mac knows; the card keeps its Forget control."
  },
  {
    "s": "There is nothing to do on the phone. It reconnects by itself while this Mac is awake with RichOS open.",
    "c": "INFORMATIONAL",
    "why": "Round 49's Not reachable errand line: there is no errand, and it says so, with the one condition that is true of the recovery (the Mac awake with RichOS open)."
  },
  {
    "s": "This phone was paired by an older version of RichOS and cannot reach Rich anymore.",
    "c": "INFORMATIONAL",
    "why": "Round 49's Older pairing: a record the retired phone web page made (push_transport web-push). The line below it says what to do and the control it names is on the same card."
  },
  {
    "s": "To keep using Rich on it, install RichConnect on the phone, then press <strong>Forget this phone</strong> below and pair it again.",
    "c": "ACTIONABLE",
    "control": "#phone-forget",
    "why": "Round 49's Older pairing errand: the control it names, Forget this phone, is on the same card, directly under it."
  },
  {
    "s": "Your phone said the six words did not match, so I stopped answering, forgot the phone and deleted the certificate this Mac was serving.",
    "c": "ACTIONABLE",
    "control": "#phone-rejected-again",
    "why": "THE MAC'S ANSWER TO THE ALARM BUTTON — Ray's nightly `.8` walk in the test VM, defect 1 (HIGH). He pressed `They do not match` on the phone; the credential really was dropped, and the sheet in front of him did not change at all — the pairing card stayed up with the six words under it, and the Mac went on answering `curl` on 8443 at t+10, 20, 30, 40, 50 and 60 s and two minutes later. *\"He has no way to know the Mac heard him.\"* One sentence, and it is a report rather than a request: what the phone said, and then the three things this Mac did about it. ACTIONABLE because he CAN change it and the control is on the screen with it: `PhoneStatus.rejected` is cleared by `phone_begin_pairing` and by nothing else, so a screen without `Set my phone up again` would be one he could not leave — Close would only put it back on the next open. The socket half is proved over real TLS by `phone::listen::tests::they_do_not_match_over_the_wire_stops_the_listener` (the port stopped answering 1 ms after the rejection went out); this half by `ui/tests/phone.js` check 9f, which also computes the sentence's contrast in both themes (5.78:1 dark, 6.38:1 light at 16px, against a 4.5:1 floor)."
  },
  {
    "s": "You said the six words did not match, so I stopped answering, forgot the phone and deleted the certificate this Mac was serving.",
    "c": "ACTIONABLE",
    "control": "#phone-rejected-again",
    "why": "The same screen as the phone's alarm button (the row above), reached from the Mac's own `They do not match` (Sage's pairing review F1): `PhoneRuntime::reject_on_mac` runs the one rejection teardown and records `StoppedBy::MAC`, so the sentence says it was him, here. One sentence, a report; `Set my phone up again` is the control that leaves it. ui/tests/phone.js check 9g presses the button and reads this sentence."
  },
  {
    "s": "A second phone used the same code, which means someone else may have seen it, so I stopped answering, forgot the phone that used it first and deleted the certificate this Mac was serving.",
    "c": "ACTIONABLE",
    "control": "#phone-rejected-again",
    "why": "Sage's spent-code alarm (F1 fix item 4): the pairing code was used correctly by a second device while the first was still unconfirmed, so two devices had it. The Mac forgets the first rather than guess which is his (`StoppedBy::CODE_USED_TWICE`), stops serving and says so in the same one-sentence shape as the other refusals. `Set my phone up again` issues a fresh code. ui/tests/phone.js check 9g."
  },
  {
    "s": "Nobody pressed They match on this Mac within five minutes, so I stopped answering, forgot the phone and deleted the certificate this Mac was serving.",
    "c": "ACTIONABLE",
    "control": "#phone-rejected-again",
    "why": "Sage's pairing review 3.1 step 6: the window's timer keeps running after a phone redeems the code, and an unconfirmed device at expiry is forgotten so an abandoned pairing never leaves a key behind (`StoppedBy::EXPIRED`). Said on the screen it happened on rather than falling back in silence (Ray's defect 3.3 was that silence); `Set my phone up again` issues a fresh code. ui/tests/phone.js check 9g."
  },
  {
    "s": "This Mac accepted your phone, but the phone never finished pairing, so I stopped answering, forgot the phone and deleted the certificate this Mac was serving.",
    "c": "ACTIONABLE",
    "control": "#phone-rejected-again",
    "why": "Sage's pair-v2 hypotheses review §2: this Mac pressed They match and the phone never used the pairing within `UNFINISHED_GRACE_MS` after the window, so the key its phone gave up on is forgotten (`StoppedBy::UNFINISHED`) rather than listed as a paired phone that can never connect, which also freed the one pairing slot. Same one-sentence shape as the other refusals; `Set my phone up again` issues a fresh code. ui/tests/phone.js check 9g reads it."
  },
  {
    "s": "A code for your phone's camera. The address is written out beside it.",
    "c": "INFORMATIONAL",
    "why": "The accessible name of a QR canvas, for a reader who cannot see it. It says the address is written out beside the code, which it is."
  },
  {
    "s": "Use Rich from your phone",
    "c": "CONTROL",
    "why": "#set-phone-open — the settings-menu row that opens the pairing screen."
  },
  {
    "s": "qr: bytes does not fit in a version 1-6 level-M symbol (106 bytes is the ceiling). Shorten the URL or extend the version table. Do not silently truncate.",
    "c": "NOT-RENDERED",
    "why": "A `throw` inside the QR encoder. Two of the three are internal invariants that can only fire on a table typo; the length ceiling is caught by `paint()` and replaced with the message it carries, which is for whoever is reading the log rather than for him — a URL too long to encode is a bug in the Mac's own address, not something he can act on."
  },
  {
    "s": "qr: interleaved codewords, the symbol holds",
    "c": "NOT-RENDERED",
    "why": "A `throw` inside the QR encoder. Two of the three are internal invariants that can only fire on a table typo; the length ceiling is caught by `paint()` and replaced with the message it carries, which is for whoever is reading the log rather than for him — a URL too long to encode is a bug in the Mac's own address, not something he can act on."
  },
  {
    "s": "qr: internal error: the payload overran the version chosen for it",
    "c": "NOT-RENDERED",
    "why": "A `throw` inside the QR encoder. Two of the three are internal invariants that can only fire on a table typo; the length ceiling is caught by `paint()` and replaced with the message it carries, which is for whoever is reading the log rather than for him — a URL too long to encode is a bug in the Mac's own address, not something he can act on."
  },
  {
    "s": ": re-snapshot {missed}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/listen.rs:429)"
  },
  {
    "s": "AES-128-GCM rejected the content key",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:264)"
  },
  {
    "s": "AES-128-GCM sealing failed",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:271)"
  },
  {
    "s": "HKDF expand refused the requested length",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:213)"
  },
  {
    "s": "HKDF fill failed",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:215)"
  },  {
    "s": "VAPID signing failed",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:173)"
  },
  {
    "s": "a P-256 JWK's x and y are 32 bytes each, got {} and {}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:595)"
  },
  {
    "s": "a device key must be a 65-byte uncompressed P-256 point or its 91-byte SPKI wrapper, got {} bytes",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:615)"
  },
  {
    "s": "a device key must be an EC P-256 JWK, got kty={kty:?} crv={crv:?}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:578)"
  },
  {
    "s": "a malformed endpoint",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:331)"
  },
  {
    "s": "a path is not valid UTF-8",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/ca.rs:273)"
  },
  {
    "s": "a phone is already paired; forget it first, which also closes the listener",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:301)"
  },
  {
    "s": "a push endpoint has no host",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:190)"
  },
  {
    "s": "a push endpoint must be https",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:187)"
  },
  {
    "s": "a subscription auth secret must be 16 bytes, got {}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:238)"
  },
  {
    "s": "a subscription p256dh must be a 65-byte uncompressed point, got {} bytes",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:232)"
  },
  {
    "s": "add-generic-password for {account} exited {}: {}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/secrets.rs:153)"
  },
  {
    "s": "could not derive the ephemeral public key",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:295)"
  },
  {
    "s": "could not generate a VAPID key",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:118)"
  },
  {
    "s": "could not generate an ephemeral key",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:292)"
  },
  {
    "s": "delete-generic-password for {account} exited {}: {}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/secrets.rs:173)"
  },
  {
    "s": "find-generic-password for {account} exited {code}: {}",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/secrets.rs:116)"
  },
  {
    "s": "no {label} block",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/ca.rs:454)"
  },
  {
    "s": "the JWK has no x",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:585)"
  },
  {
    "s": "the JWK has no y",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/device.rs:591)"
  },
  {
    "s": "the content-encoding salt must be 16 bytes",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:243)"
  },
  {
    "s": "the derived nonce was not 12 bytes",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:269)"
  },
  {
    "s": "the stored authority key is not text",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/ca.rs:104)"
  },
  {
    "s": "the stored leaf key is not text",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/ca.rs:127)"
  },
  {
    "s": "the subscription's public key is not a valid P-256 point",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/push.rs:301)"
  },
  {
    "s": "the system random source refused",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/mod.rs:249)"
  },
  {
    "s": "this Mac has no address the phone could reach, so there is nothing to listen on",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/listen.rs:149)"
  },
  {
    "s": "this Mac has no conversation to add to yet",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/bridge.rs:96)"
  },
  {
    "s": "this Mac has no conversation yet",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/bridge.rs:146)"
  },
  {
    "s": "this Mac publishes no local host name, so there is no address the phone could use",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/names.rs:109)"
  },

  {
    "s": "unterminated {label} block",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/ca.rs:457)"
  },
  {
    "s": "{address} is every interface at once, which this channel never binds; give it the addresses this Mac actually answers on",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/listen.rs:155)"
  },
  {
    "s": "{address} is not an address a server binds",
    "c": "NOT-RENDERED",
    "why": "An internal `PhoneError` string. It is the Display form, which goes to the Mac's own log (`eprintln!`) and never to the webview: every refusal on the network is a flat 404 with an empty body, and the two commands that can surface a failure at all — `phone_begin_pairing` and `phone_forget` — map it through `PhoneError::ceo_sentence` first. This scrape sees it because it sits beside `Err(` in the command layer's crate, which is the one shape RUST_CEO_CONTEXT cannot tell apart from CEO copy. (richos/app/src-tauri/src/phone/listen.rs:160)"
  },
  // -------------------------------------------------------------------------------------
  // THE TAILSCALE PATH AND THE IDENTITY TRAP (CEO §61 / §61.1, 2026-09-19) — `ui/phone.js`,
  // `src-tauri/src/phone/tailnet.rs` and `src-tauri/src/opener.rs`.
  //
  // THE SHAPE OF THIS BLOCK IS THE SHAPE OF THE SCREENS. Most of it is FRAGMENTs, and that
  // is the point rather than an evasion: every sentence §61.1 required is composed at run
  // time around a string the Mac read off `tailscale status --json` — the provider and the
  // login name — because *"use the same account"* is advice nobody can follow when the one
  // thing they do not know is which account they used. A literal that ends mid-sentence is
  // what naming the account looks like in source.
  //
  // THE INSTRUCTIONS ARE ACTIONABLE AND THEY POINT AT `#phone-ts-open`, the control that
  // opens the exact thing the sentence names. Before 2026-09-19 the app could not open a
  // URL at all, so these sentences were instructions with nothing beside them but an
  // address to retype.
  // -------------------------------------------------------------------------------------
  {
    "s": ") is on this network but Tailscale is switched off on it. Turn it on in the Tailscale app.",
    "c": "FRAGMENT",
    "why": "Part of the sentence that says where the phone is (CEO §61.1 detection half). Composed at run time from the device name the daemon reports, so it never renders on its own. The whole sentence is one of three — on this network; on this network but switched off; not here yet, sign in with <account> — and `ui/tests/phone.js` checks 14 and 15 assert all three."
  },
  {
    "s": ") is on this network.",
    "c": "FRAGMENT",
    "why": "Part of the sentence that says where the phone is (CEO §61.1 detection half). Composed at run time from the device name the daemon reports, so it never renders on its own. The whole sentence is one of three — on this network; on this network but switched off; not here yet, sign in with <account> — and `ui/tests/phone.js` checks 14 and 15 assert all three."
  },
  {
    "s": ", then come back here. Reinstalling the app will not help: the identity is the only thing that decides it.",
    "c": "FRAGMENT",
    "why": "Part of the sentence that says where the phone is (CEO §61.1 detection half). Composed at run time from the device name the daemon reports, so it never renders on its own. The whole sentence is one of three — on this network; on this network but switched off; not here yet, sign in with <account> — and `ui/tests/phone.js` checks 14 and 15 assert all three."
  },
  {
    "s": "</strong>, exactly what this Mac used, even if you would normally keep your phone and your Mac apart. Nothing else connects them.",
    "c": "FRAGMENT",
    "why": "The tail of the phone step's why-line, joined to the account phrase the Mac read off `status --json`. It never renders on its own; `ui/tests/phone.js` check 13 asserts the whole sentence names the provider and login name."
  },
  {
    "s": "</strong>, the same one this Mac is signed in to. A different provider makes a different network and then the two will never see each other.",
    "c": "FRAGMENT",
    "why": "The tail of step 2 of the phone steps, joined to the account phrase. It never renders on its own — the sentence it belongs to is the one that tells the user WHICH identity to use, which is the whole of §61.1."
  },
  {
    "s": "Your phone reaches this Mac over your own Tailscale network, from anywhere it has a signal. The connection to this Mac is encrypted, your conversations stay here and it costs one free Tailscale account signed in on both devices.",
    "c": "INFORMATIONAL",
    "why": "One of the three leads the phone sheet opens with, chosen by the option he picked — and once a phone is paired, by `paired_via` on the device record rather than by the sheet's forgotten route. It was ONE fixed sentence describing the home-network option, and it stayed on screen word for word after he pressed \"Anywhere\", which is not the home network and does involve making an account: every screen of the path §61 exists for opened by telling him the opposite of the path he was on (Ray's candidate .11 walk, defect 3.1, screenshots 13, 14, 15 and 17). INFORMATIONAL: it is the standing description of the arrangement, and the controls that change the arrangement are the route buttons on the screen below it. `ui/tests/phone.js` check 9c walks all three. This is the Anywhere path. It deliberately does NOT repeat the home path's \"nothing of what you say goes anywhere else\": on the tailnet the packets are encrypted end to end between the two devices but can be relayed by Tailscale's own servers when a direct connection cannot be made, so the claim is about what is encrypted and where the conversation is kept, both of which this Mac can stand behind."
  },
  {
    "s": "Pairing codes run out on purpose, so one left on a screen cannot be used later. Nothing is wrong and nothing was lost. Press Show me another code and a fresh one appears here.",
    "c": "ACTIONABLE",
    "control": "#phone-refresh",
    "why": "The expiry block on the pairing screen (`#phone-expired`), and the fix for Ray's candidate .11 defect 3.3. A code used to run out in silence: the Mac dropped the window, the next poll came back without one, and the dialog fell back to an earlier screen with the QR, the code and the six words gone and nothing said — \"he comes back to a screen that looks like he imagined the whole thing\". It is ACTIONABLE and the control is the button immediately below it, which is the one thing on that screen. The state is derived from the Mac rather than from this sheet: serving, nothing paired, no live code means the window ran out, and that survives the sheet being closed and reopened. `ui/tests/phone.js` check 8 asserts the screen does not move, shows no code, says what happened and offers another."
  },
  {
    "s": "That code has run out. Ask for another one.",
    "c": "ACTIONABLE",
    "control": "#phone-refresh",
    "why": "The countdown's own last frame, one second before the expiry block above takes over. It read \"That code has expired.\" and now reads \"run out\", which is the word the block beside it uses — one event should not have two names on one screen. Same control: the button that issues a fresh code."
  },
  {
    "s": "Forgetting it here stops this Mac answering it, deletes the keys and stops this Mac answering at its Tailscale name. There is nothing to remove from your phone.",
    "c": "ACTIONABLE",
    "control": "#phone-forget",
    "why": "One of the five answers the paired card picks between, and the reason it picks rather than defaults: the copy is derived from `paired_via` and `platform` on the device record (`src-tauri/src/phone/device.rs`), recorded once at pairing. It used to be two paragraphs in the markup chosen by the sheet's own route variable, which `open()` resets on every open — so reopening the card for a paired Android phone on the Tailscale path printed iOS profile-removal steps for a certificate that path never installs (Ray's candidate .11 walk, defect 3.2, reproduced twice). `ui/tests/phone.js` check 9b walks all five and asserts the second open says exactly what the first did. It is ACTIONABLE for the same reason the sixteen home-path taps are: the thing acted on is his phone, and the one control the whole block is about is the button that forgets it. This is the Tailscale path, on any phone: no profile is ever installed on it."
  },
  {
    "s": "Download it, install it, then come back here. This screen moves on by itself when it sees it.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 2, the second half: what to do and that the screen will move on by itself. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "I can only open the pages these screens name.",
    "c": "NOT-RENDERED",
    "why": "`src-tauri/src/opener.rs`'s own refusal. It does NOT reach the screen: `openExternal` in `phone.js` discards the error and shows its own sentence, because a Mac that would not open a page needs to be told to read the address printed above it rather than told which table the address was not in. The string exists for the Mac's log."
  },
  {
    "s": "I cannot tell which identity this Mac is signed in to. Whichever it is, sign in with exactly the same one on your phone.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-start",
    "why": "The honest answer when the daemon reports a name but no identity for it: the screen cannot say WHICH account to reuse, so it says so and still says what to do. §61.1's whole point is that \"use the same account\" is advice nobody can follow — this is the one case where that is all there is, and it is said plainly rather than dressed up."
  },
  {
    "s": "I could not find Tailscale on this Mac to open it.",
    "c": "NOT-RENDERED",
    "why": "`src-tauri/src/opener.rs`'s own refusal. It does NOT reach the screen: `openExternal` in `phone.js` discards the error and shows its own sentence, because a Mac that would not open a page needs to be told to read the address printed above it rather than told which table the address was not in. The string exists for the Mac's log."
  },
  {
    "s": "I could not open that on this Mac. The address is written out above. Type it into your browser.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "What the screen says when the Mac would not open the address. The control is the one that just failed — trying again is the first thing to do — and the sentence points at the address printed above it, which is why it is printed: Urban's §2, a control that opens somewhere the user cannot see first is asking for trust it has not earned."
  },
  {
    "s": "Install Tailscale on this Mac",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 2's heading. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "Open the Tailscale console",
    "c": "CONTROL",
    "why": "#phone-ts-open's label on Screen 7. It opens `console.tailscale.com/admin/dns`, which is one of five addresses `src-tauri/src/opener.rs` will open and the only one that screen names."
  },
  {
    "s": "Sign in to Tailscale on this Mac",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 3's heading. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "Sign in with <strong>",
    "c": "FRAGMENT",
    "why": "The head of step 2 of the phone steps, joined to the account phrase. Never rendered alone."
  },
  {
    "s": "Sign in with the <strong>same</strong> identity you used on this Mac. A different provider makes a different network and then the two will never see each other.",
    "c": "ACTIONABLE",
    "control": "#phone-refresh",
    "why": "Step 2 of the phone steps when the Mac cannot name its own account — the generic form of the sentence §61.1 exists for. One of the phone-side steps on the Tailscale route (CEO §61 / §61.1). It is an instruction and therefore not INFORMATIONAL — but the thing the user acts on is their phone, not this window, so the control named is the one control the whole block is about: the button that issues a fresh code. Same reasoning, and the same control, as the sixteen home-path taps above. `ui/tests/phone.js` check 13 asserts this block opens with the why and names the account the Mac signed in with."
  },
  {
    "s": "Tailscale gives each machine a name on your network and this Mac does not have one I can use. In Tailscale's own admin console, turn on MagicDNS and HTTPS certificates for your network, then come back.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 7: signed in, and the tailnet has not been told to issue certificates. MagicDNS is named because it is Tailscale's own label for the switch and the only string that will let somebody find it. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "Tailscale is installed here but not signed in. Open it and sign in. Any of the sign-in choices it offers is fine and the free plan is enough. I cannot do this part for you.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 3's first note. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "Tailscale is not running.",
    "c": "NOT-RENDERED",
    "why": "The `tailscale` command line's OWN stderr sentence, quoted in `tailnet.rs` only so `Diagnostic::classify` can recognize it. The raw text never leaves that module — it can carry a `tskey-…` — and what the screen shows is the state's own sentence instead."
  },
  {
    "s": "Tailscale is signed in, but this Mac has no name yet",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "Screen 7's heading. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "Tailscale is somebody else's app and it is free for one person. It gives this Mac a name your phone can reach from anywhere and it is the whole reason this path has no certificate in it.",
    "c": "INFORMATIONAL",
    "why": "What Tailscale is and why this path uses somebody else's app, said once before the user installs it. Nothing to do in this sentence — the doing is in the note under it and in `#phone-ts-open` beside it, which is where the instruction lives."
  },
  {
    "s": "Waiting for your phone to join…",
    "c": "INFORMATIONAL",
    "why": "The phone-watch line before the grace window elapses. Genuinely nothing to do: the phone is being installed and signed in to somewhere else, and calling that a mistake before a measured wait would be the screen guessing — which is the failure §61.1 is about, in the other direction."
  },
  {
    "s": "Whichever you pick, you will sign in to the SAME one on your phone: your Tailscale account is your private network and devices signed in to it are what can reach each other. Nothing else connects them.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-open",
    "why": "The identity warning in its short form, on the screen where the account is actually created — §61.1's \"before a RichOS user creates any Tailscale account\". Telling somebody afterwards is telling them after they have already chosen, and the fix by then is a sign-out. One of Urban's three \"something is happening in somebody else's software\" screens (§3 rows 2, 3 and 5). Detection moves the screen on by itself; `#phone-ts-open` is the control that opens the exact thing the sentence names — the download page, the Tailscale app, or the admin console — and the address stays written out beside it. `ui/tests/phone.js` check 16 asserts both, on all three screens."
  },
  {
    "s": "You signed in with <strong>",
    "c": "FRAGMENT",
    "why": "The head of the sentence that names the identity the Mac signed in with; the account phrase and the instruction are appended at run time. It gained its `<strong>` for Urban's G14 — this is the screen that names the account FIRST and it was the one screen that gave it no weight, while the two screens after it set the same account in bold. `ui/tests/phone.js` check 12 asserts the whole of it and check 26 asserts the weight and the position."
  },
  {
    "s": "</strong>. Use exactly this on your phone.",
    "c": "FRAGMENT",
    "why": "The tail of that same sentence, after the account phrase. It never renders on its own, and it exists as a separate literal only because Urban's G14 put the account in `<strong>` — before that the line was one `textContent` assignment. `ui/tests/phone.js` check 26."
  },
  {
    "s": "Your Tailscale account <strong>is</strong> your private network. Devices signed in to it can reach each other. So on your phone, sign in with <strong>",
    "c": "FRAGMENT",
    "why": "The head of the phone step's why-line when the Mac CAN name its account; the account phrase and the tail are appended. Never rendered alone."
  },
  {
    "s": "Your Tailscale account <strong>is</strong> your private network. Devices signed in to it can reach each other. So sign in on your phone with the same account you used on your Mac, even if you normally keep them separate. Nothing else connects them.",
    "c": "ACTIONABLE",
    "control": "#phone-refresh",
    "why": "The phone step's why-line when the Mac cannot name its account. It comes before the steps deliberately: it is asking the user to break a habit — *\"I would normally absolutely NEVER use the same identity on the Mac and on the phone\"* — and an instruction without its reason is one they will follow correctly and wrongly. One of the phone-side steps on the Tailscale route (CEO §61 / §61.1). It is an instruction and therefore not INFORMATIONAL — but the thing the user acts on is their phone, not this window, so the control named is the one control the whole block is about: the button that issues a fresh code. Same reasoning, and the same control, as the sixteen home-path taps above. `ui/tests/phone.js` check 13 asserts this block opens with the why and names the account the Mac signed in with."
  },
  {
    "s": "Your phone (",
    "c": "FRAGMENT",
    "why": "Part of the sentence that says where the phone is (CEO §61.1 detection half). Composed at run time from the device name the daemon reports, so it never renders on its own. The whole sentence is one of three — on this network; on this network but switched off; not here yet, sign in with <account> — and `ui/tests/phone.js` checks 14 and 15 assert all three."
  },
  {
    "s": "Your phone is not on this network yet. On the phone, sign in with",
    "c": "FRAGMENT",
    "why": "Part of the sentence that says where the phone is (CEO §61.1 detection half). Composed at run time from the device name the daemon reports, so it never renders on its own. The whole sentence is one of three — on this network; on this network but switched off; not here yet, sign in with <account> — and `ui/tests/phone.js` checks 14 and 15 assert all three."
  },
  {
    "s": "Your phone is not on this network yet. On the phone, sign in with the same account this Mac uses, then come back here. Reinstalling the app will not help: the identity is the only thing that decides it.",
    "c": "ACTIONABLE",
    "control": "#phone-ts-start",
    "why": "The mismatch, named, when the Mac cannot name its own account. A phone signed in to a different identity is in a different tailnet and appears nowhere at all, so its absence is the evidence — and the sentence also closes the loop the CEO actually ran: reinstalling the app three times. The control is the one on the screen this renders on."
  },
  {
    "s": "a certificate chain with nothing in it",
    "c": "NOT-RENDERED",
    "why": "`listen.rs`'s own refusal when a certificate chain arrives empty. It becomes `PhoneError::Crypto`, and every phone error the screen can reach goes through `ceo_sentence()` — the detail goes to the log, exactly as the thirty rows above this block record."
  },
  {
    "s": "this Mac would not open it.",
    "c": "NOT-RENDERED",
    "why": "`src-tauri/src/opener.rs`'s own refusal. It does NOT reach the screen: `openExternal` in `phone.js` discards the error and shows its own sentence, because a Mac that would not open a page needs to be told to read the address printed above it rather than told which table the address was not in. The string exists for the Mac's log."
  },
  {
    "s": "A code is live for",
    "c": "FRAGMENT",
    "why": "The head of the Settings row's second line (`phone.js` `settingsLine`), completed by `remaining()` — the SAME helper the sheet's countdown is built from, so the row and the sheet can never state different amounts of time. Rendered as one sentence: \"A code is live for 4 more minutes\". Ray's candidate-.16 defect D2: with port 8443 open and a code live, `#set-phone-open` read `Use Rich from your phone >` and nothing else, byte-for-byte the row it is with nothing happening. The whole sentence is ACTIONABLE and its control is the row it sits in — `#set-phone-open` opens the sheet with `Stop and go back` on it — and `ui/tests/settings-fit.js` (two D2 checks) asserts the words, the 16px floor and the absence of a line when there is nothing to say."
  },
  {
    "s": "<div class=\"overlay-panel\"> <!-- THE BOX THAT SCROLLS, AND IT IS NOT THE PANEL ANY MORE. The panel is a flex column of exactly two children: this, which scrolls and the action row below, which does not. See .phone-scroll and .phone-actions in style.css for the measurements that forced the split and for why a sticky footer over one scrollport was tried first and rejected. Everything the sheet says lives in here; the way out lives underneath it and never moves. --> <div id=\"phone-scroll\" class=\"phone-scroll\"> <h2 id=\"phone-title\" class=\"overlay-title\">Use Rich from your phone</h2> <!-- ONE LEAD, TRUE OF THE ONE PATH. It was a fixed sentence describing the option he had not chosen: it stayed on screen unchanged after he chose the other one, so every screen opened by telling him the opposite of where he was (Ray's candidate .11 defect 3.1, screenshots 13, 14, 15 and 17). The fix then was to key it off the route; CEO 61 removed the route, so the key went with it. Filled from LEAD below. --> <p class=\"overlay-note\" id=\"phone-lead\"></p> <div id=\"phone-route-choice\" hidden class=\"desk-card-actions\"> <button id=\"phone-use-connect\" type=\"button\" class=\"desk-btn\">RichConnect for RichOS</button> <button id=\"phone-use-tailnet\" type=\"button\" class=\"desk-btn\">Use Tailscale</button> </div> <div id=\"phone-connect\" hidden> <h3 class=\"phone-step-title\">RichConnect for RichOS</h3> <p class=\"overlay-note\">Reach this Mac from your phone without setting up a VPN. Your Mac must stay awake with RichOS running.</p> <p class=\"overlay-note\">Connections are encrypted through Cloudflare. Cloudflare can process the traffic; conversations are stored on your devices.</p> <p id=\"phone-connect-status\" class=\"overlay-note\" role=\"status\"></p> <div class=\"desk-card-actions\"> <button id=\"phone-connect-start\" type=\"button\" class=\"desk-btn\">Set up RichConnect for RichOS</button> <button id=\"phone-connect-disable\" type=\"button\" class=\"desk-btn\" hidden>Turn off RichConnect for RichOS</button> </div> </div> <!-- SCREEN 6 — THE PAIRED CARD, AND IT NOW HAS A TOP — Urban's G8. *\"Paired card has no heading and one text color for all five paragraphs — the actionable line reads like housekeeping.\"* Every line on it was --ink-soft at one size and one weight, labels and paragraphs alike: he measured \"Forget this phone\" and \"Close\" at 5.78:1, identical to the four paragraphs above them (Ray's frames 21 and 22). A card where nothing is the top and nothing is the point. So the phone's own name is the heading — it is what the card is ABOUT and it is the one string on it that changes — and the push line, which is the only line that asks the reader to go and do something, is the one that takes --ink. --> <div id=\"phone-paired\" hidden> <!-- ROUND 49: THE PHONE'S NAME, AND ITS CONNECTION BESIDE IT. The chip is a status, not a second button: no hover, no cursor, no focus stop. Its dot is the non-text indicator and its word is text in --ink. Hidden while the pairing itself is still a question. --> <div class=\"phone-card-head\"> <h3 class=\"phone-step-title\" id=\"phone-device-name\"></h3> <span class=\"phone-chip\" id=\"phone-chip\" role=\"status\" hidden><span class=\"phone-chip-dot\" aria-hidden=\"true\"></span><span id=\"phone-chip-word\"></span></span> </div> <!-- THE MAC DOES NOT SETTLE A QUESTION THE PERSON HAS NOT ANSWERED YET. This line was the fixed string \"It is paired. Open Rich on it and keep talking.\" and it was on screen while the phone, beside it, was still asking \"They match — pair this phone\" / \"They do not match\" (Ray's nightly .7, defect 2, his frame 13). The six words exist so a person can detect that something other than his Mac answered; a Mac that announces the answer first teaches him the check is ceremonial. It is filled from status.fingerprintConfirmed — the Mac's own record, never anything this sheet remembers. NO BACKTICK IN THIS FILE'S MARKUP, EVER: it is one template literal, so a backtick in a comment ends the string and takes the whole sheet with it. --> <p class=\"overlay-note\" id=\"phone-paired-state\"></p> <!-- AND THE WORDS THEMSELVES, WHILE HE IS BEING ASKED ABOUT THEM. The pairing screen that carries them is hidden the instant \"paired\" flips, which is the same instant the phone starts asking him to compare — so the Mac took its half of the comparison off the screen at exactly the moment he needed it. They go away once he has answered: a fingerprint nobody is checking is chrome. --> <p class=\"phone-words\" id=\"phone-paired-words\" hidden></p> <!-- THE PRESS ON THIS MAC, AND IT IS THE ONLY THING THAT LETS THE PHONE IN — Sage's pairing review F1 (High), richos-hq docs/research/2026-09-24-richconnect-pairing-protocol-review.md. The phone's own \"They match\" was the only confirmation the Mac ever recorded and the device being judged performed the judgment: anybody who saw the code on this screen could pair first and confirm themselves. Until one of these two is pressed the phone's key can answer the six words and do nothing else. \"They do not match\" is the same teardown the phone's own answer runs. Both are kept out of the sheet's first focus (data-no-autofocus): a pairing is not something a reflexive Return may settle. --> <div class=\"desk-card-actions\" id=\"phone-mac-answer\" hidden> <button id=\"phone-mac-match\" class=\"desk-btn desk-btn--confirm\" type=\"button\" data-no-autofocus>They match</button> <button id=\"phone-mac-mismatch\" class=\"desk-btn\" type=\"button\" data-no-autofocus>They do not match</button> </div> <!-- THE SPENT-CODE ALARM, AFTER HE HAD ALREADY CONFIRMED (Sage F1 item 4, \"keep it and warn\"): the phone stays and he is told somebody else used its code. --> <p class=\"overlay-note\" id=\"phone-code-reused\" role=\"status\" hidden></p> <!-- THE ONE LINE ON THIS CARD WITH AN ERRAND IN IT, in --ink, with the icon that says which kind (round 49): the bell when the phone can reach him, the struck bell or the phone when something is still to do on it, the circular arrow when there is nothing to do. --> <p class=\"overlay-note phone-push-line\" id=\"phone-push-state\"><span class=\"phone-push-icon\" id=\"phone-push-icon\" aria-hidden=\"true\"></span><span id=\"phone-push-text\"></span></p> <!-- SCREEN 6's LIMIT, on the one screen where they live with it. The route chooser used to carry it too, on the option it was a condition of; that screen is gone (CEO 61), so this is the one place it is said — and it is not repeated on the screens in between, because a limitation on every screen is nagging. --> <p class=\"overlay-note\" id=\"phone-ts-limit\" hidden></p> <!-- ONE FORGET NOTE, FILLED FROM THE DEVICE RECORD. It was two paragraphs, one shown and one hidden, chosen by the sheet's own route variable — which is forgotten on every open by design, so reopening this card for a paired phone redrew the other path's iOS profile-removal steps. Ray's candidate .11 defect 3.2 caught it on an ANDROID phone that had paired over Tailscale and had nothing installed on it at all. One node, filled from status.pairedVia, is the only shape in which the two cannot disagree — see forgetNoteFor below. --> <!-- ROUND 49: the divider between the phone's own lines and the forget note, so the errand is not read as part of the housekeeping under it. Decoration, as the app's dividers are. --> <hr class=\"phone-card-rule\" id=\"phone-card-rule\"> <p class=\"overlay-note\" id=\"phone-forget-note\"></p> <div class=\"desk-card-actions\"> <button id=\"phone-forget\" class=\"desk-btn\" type=\"button\">Forget this phone</button> </div> </div> <!-- SCREEN 5 — THE CODE, AND THEN THE FOUR THINGS TO DO ON THE PHONE. There is no second version of this screen any more. It used to carry, below the code, two unverified-certificate warnings, a trust QR and sixteen numbered taps through Apple's settings — the home path's half — hidden on the Tailscale route and shown on the other one. CEO §61 leaves one route, so those are gone from the product rather than hidden behind a condition and with them the whole class of defect where the wrong half was drawn (Urban's blocker \"esc-20260919T041857Z-640acd39\", Ray's candidate .11 defect 3.1). THE CODE IS FIRST — Urban's G3 and G4. At 1024x700, the app's own minimum and the size it restores itself to, this screen is about three viewport heights tall and pressing \"Set my phone up\" used to land on a wall of instruction with the QR, the six words, the countdown and the only Close all out of sight (his frames 04 and 05). *\"The four phone steps are preparation for a person who has not started; the code is what a person who is standing there with their phone needs. Order the screen for the second person.\"* IT IS THE MARKUP'S OWN ORDER NOW, not a node moved at render time. The mover existed because the other path numbered its headings 1, 2, 3 and the numbers were load-bearing — the certificate at step 1 was what made the address at step 2 open at all — so the code could not go above it there. With one path there is no sequence to contradict and a subtree that is re-inserted on every two-second poll is a subtree that can take the focus out of itself. --> <div id=\"phone-pairing\" hidden> <!-- Sage's F9: Android has its own RichOS app now (CEO 76), so the line no longer sends Android to the web app. --> <p id=\"phone-connect-pair-help\" class=\"overlay-note\" hidden>In the RichOS app on your phone, scan this code. Then compare the six words on both screens.</p> <!-- IT IS HIDDEN AS A WHOLE WHEN THERE IS NO CODE. Every one of its children was already emptied on expiry (Ray's defect 3.3 and his defect B for the last of them); with the block at the top of the screen an empty wrapper is a gap where the thing he came for used to be, so the container goes with its contents. --> <div id=\"phone-code-block\"> <h3 class=\"phone-step-title\" id=\"phone-code-title\">Point your phone's camera at this</h3> <div class=\"phone-qr-row\"> <canvas id=\"phone-qr-pair\" class=\"phone-qr\" width=\"1\" height=\"1\" role=\"img\"></canvas> <div> <p class=\"overlay-note phone-url\" id=\"phone-pair-url\"></p> <p class=\"overlay-note\" id=\"phone-countdown\" role=\"status\"></p> </div> </div> <h3 class=\"phone-step-title\" id=\"phone-words-title\">Check the six words match</h3> <!-- IT GOES WITH THE CODE, AND IT NAMES A CONTROL THAT IS ON THE SCREEN. Ray's candidate-.12 defect B: after the code ran out this paragraph stayed, telling him to compare against \"these six\" with no six words under it and to \"tap Cancel\" with no Cancel button anywhere in the sheet (frame 19). Two things a person is asked to do that are not there. The heading above it and the words below it were already cleared with the code; this one was missed, so it is now hidden by the same live test they are — and the control it names is Close, which is the button this sheet actually has (id phone-close and the sheet's own data-dismiss). --> <!-- AND THE WORDS ARE NOT HERE ANY MORE — Sage's review 3.1 steps 1 and 4. They used to be printed beside the code before any phone had arrived, which made them carry nothing the code itself does not: anybody who could see the code could see the words. They are now derived over the key the phone actually registered, so they can only exist once a phone has reached this Mac and they appear on the paired card beside the two buttons that answer them. --> <p class=\"overlay-note\" id=\"phone-words-note\">Once your phone opens this code, six words appear on it and on this Mac. If they are the same six, press They match here. If they are not, press They do not match.</p> </div> <!-- THESE FOUR STEPS ARE THE CEO'S OWN, AND THEY OVERRIDE URBAN'S THREE. He installed and uninstalled Tailscale on Android THREE TIMES looking for a \"connect to Mac\" step that does not exist. Urban's Screen 5 had three steps and stopped at \"sign in\", which is where that hunt begins: the app is signed in, nothing says it is finished and the user goes looking for the pairing screen Tailscale does not have. So the two missing steps — the VPN permission prompt and the switch reading Connected — are what end the hunt and the sentence below says outright that the thing he was hunting for is not there. Recorded in docs/verification/tailscale-path-2026-09-18.md. NOTHING ABOUT TAILNETS, MagicDNS OR MACHINE NAMES ON THIS SCREEN, by the same ruling. Those words belong on the Mac's own screens; here they are vocabulary for a thing the user does not have to think about. --> <div id=\"phone-ts-steps\"> <h3 class=\"phone-step-title\">On your phone, four things</h3> <!-- THE WHY COMES BEFORE THE STEPS and it is here because the CEO said it is not obvious: *\"in hindsight this sounds obvious, but it's absolutely NOT obvious at all. Especially given that I would normally absolutely NEVER use the same identity on the Mac and on the phone.\"* A person whose habit is to keep two identities apart will follow a step that says \"sign in\" and use the WRONG one, correctly by their own lights and the result is two networks that never see each other with nothing on either screen saying why. So the reason is given before the instruction and it names the habit it is asking them to break. --> <p class=\"overlay-note\" id=\"phone-ts-why\"></p> <ol class=\"phone-steps\"> <li class=\"overlay-note\">Install Tailscale from the store.</li> <li class=\"overlay-note\" id=\"phone-ts-step2\">Sign in with the <strong>same</strong> identity you used on this Mac. A different provider makes a different network and then the two will never see each other.</li> <li class=\"overlay-note\">Allow the VPN connection your phone asks about.</li> <li class=\"overlay-note\">The switch says Connected.</li> </ol> <p class=\"overlay-note phone-url\" id=\"phone-ts-store\"></p> <p class=\"overlay-note\"><strong>There is no pairing step in Tailscale.</strong> Sign in with the same account on both devices and they are connected.</p> <!-- THE MISMATCH IS DETECTED, NOT ONLY DESCRIBED — the CEO puts it at 9 in 10 users. A phone on the SAME account shows up in the daemon's own Peer list; one on a different provider's account is in a different tailnet and shows up nowhere. So this line is evidence rather than advice and it names the account to use. --> <p class=\"overlay-note\" id=\"phone-ts-peer\" role=\"status\"></p> <!-- THE TRIPWIRE, AND IT IS NOW THE ONLY SENTENCE IN THE PRODUCT ABOUT INSTALLING ANYTHING ON A PHONE. Nothing this Mac serves asks for a profile any more, so a phone that is asked for one is on an origin that is not this Mac's — and the only person who can notice that is the person holding the phone. --> <p class=\"overlay-note\">Nothing has to be installed on your phone for this. If your phone asks you to install a profile, something is wrong. Tell me.</p> </div> <!-- THE ONE FAILURE THIS PATH ACTUALLY DIES OF, named where it happens. Sage's §2.3 failure mode is that the name simply stops resolving; from the phone that looks like \"cannot connect\" with nothing saying why and two different Tailscale accounts produce exactly that, silently. --> <p class=\"overlay-note\" id=\"phone-ts-failure\" hidden>If the code opens to a page that cannot connect, your phone is signed in to a different Tailscale account than this Mac.</p> <!-- WHAT HAPPENS WHEN THE CODE RUNS OUT, ON THE SCREEN IT RAN OUT ON. It used to happen in silence: the Mac dropped the window, the next poll returned no code and the dialog fell back to an earlier screen with the QR, the code and the six words simply gone. Ray's candidate .11 defect 3.3 — \"he comes back to a screen that looks like he imagined the whole thing\". The screen stays; the code is replaced by this. --> <div id=\"phone-expired\" hidden> <h3 class=\"phone-step-title\">That code ran out</h3> <p class=\"overlay-note\" id=\"phone-expired-note\" role=\"status\"></p> </div> <!-- THE WAY BACK OUT, ON THE ONE SCREEN THAT DID NOT HAVE ONE — Urban's G2. *\"Once Set my phone up is pressed, the route chooser is unreachable for the life of the app process\"* — the expired state sets \"pairing\" as well, so waiting did not give it back either and he could not re-reach \"This Mac is ready\" in dark at all after his walk. **THE CONTROL SURVIVES ITS OWN NAME.** It used to read \"Pick a different way\", which named the chooser it returned to; with one path there is no different way to pick and the half of this button that was never about the chooser is the half that matters — it STOPS SERVING. It undoes a socket and a live code, which is why it calls phone_stop_pairing rather than only redrawing and the screen it returns to is \"This Mac is ready\". See PhoneRuntime::stop_pairing for why that is not phone_forget. The four plain copies of this control — on the identity screen, on the two waiting screens and on \"This Mac is ready\" — are gone with the chooser they led to. Nothing was behind them to put down and a button that returns to the screen you are already on is a button that does nothing. Close is on every screen and always was. **AND THE TWO OF THEM NOW LIVE IN THE FOOTER, NOT HERE** — Ray's candidate-.16 new defect. Measured in this harness at 1024x700, dark, with a code live: the panel is 592px tall in a 700px window and its content is 1196px, so on a REOPENED sheet the three controls sat at window y 1040..1116 — \"Show me another code\", \"Stop and go back\" and \"Close\", none of them on screen, under sixteen steps of how-to. Ray read the same thing off AX on the real app: y=1175..1364 against a window bottom of y=792. See .phone-actions in style.css for the pin. --> </div> <!-- SCREEN 0 — THE IDENTITY TRAP, AND IT COMES BEFORE THE DOWNLOAD. CEO §61.1, his ruling in his own words: *\"this barrier or I would call it stupidity would need to be made ABSOLUTELY UBER MEGA SUPER CRYSTAL-CLEAR to ever user of RichOS\"*. What he hit: Tailscale has no email-and-password sign-in, only \"Sign in with Apple / Google / Microsoft / GitHub\"; the account IS the network; he signed in with Apple on the Mac and Google on the Android, got two networks that cannot see each other and REINSTALLED Tailscale on the Android three times looking for a \"connect to Mac\" step that does not exist. Nothing on Tailscale's screens says any of this. **WHY IT IS ITS OWN SCREEN AND NOT A LINE ON THE DOWNLOAD SCREEN.** By the time somebody is on the download screen the next thing they do is create the account and the choice of identity is made inside somebody else's sign-in sheet where nothing of ours can reach them. A warning that arrives after that choice is a warning that costs a sign-out. His own sentence is the reason it cannot be a footnote: *\"in hindsight this sounds obvious, but it's absolutely NOT obvious at all. Especially given that I would normally absolutely NEVER use the same identity on the Mac and on the phone.\"* It is shown while the Mac has no Tailscale account yet — which is exactly the window in which the choice can still be made freely — and never again after detection can name one, because from then on the screens say WHICH account rather than warning about the choice. --> <div id=\"phone-identity\" hidden> <h3 class=\"phone-step-title\">First: Tailscale has no password</h3> <p class=\"overlay-note\">Tailscale has no username and password. It only offers <strong>Sign in with Google</strong>, <strong>Apple</strong>, <strong>Microsoft</strong> or <strong>GitHub</strong>. Whichever one you pick, that identity <strong>is</strong> your private network.</p> <p class=\"overlay-note\">So this Mac and your phone have to sign in with the <strong>same</strong> one. Two different identities make two separate networks that cannot see each other and neither device says so: the phone simply never finds this Mac.</p> <p class=\"overlay-note\">There is no \"connect to my Mac\" step in Tailscale, on either device. Signing in on both with the same identity is the whole connection. If the phone cannot find this Mac, reinstalling Tailscale will not help: the identity is the only thing that decides it.</p> <p class=\"overlay-note\">If you would rather not use a personal identity on both devices, make one that is only for this: a new Google account, which costs nothing. Sign in with that one here and on the phone.</p> <div class=\"desk-card-actions\"> <button id=\"phone-identity-ok\" class=\"desk-btn desk-btn--confirm\" type=\"button\">I understand, show me what to do</button> </div> </div> <!-- SCREENS 2, 3 and 7 — the three \"something is happening elsewhere\" states. One block, because they differ only in their words and their one address: each is a thing the user does in somebody else's software and detection is what moves the screen on. --> <div id=\"phone-ts-wait\" hidden> <h3 class=\"phone-step-title\" id=\"phone-ts-heading\"></h3> <p class=\"overlay-note\" id=\"phone-ts-note1\"></p> <p class=\"overlay-note\" id=\"phone-ts-note2\"></p> <p class=\"overlay-note phone-url\" id=\"phone-ts-url\"></p> <div class=\"desk-card-actions\"> <button id=\"phone-ts-open\" class=\"desk-btn desk-btn--confirm\" type=\"button\"></button> <button id=\"phone-ts-recheck\" class=\"desk-btn\" type=\"button\">Check again</button> </div> </div> <!-- SCREEN 4 — THIS MAC IS READY. No separate \"turn serving on\": once the name is known there is no decision left, so \"Set my phone up\" does both, under the label the product already uses. --> <div id=\"phone-ts-ready\" hidden> <h3 class=\"phone-step-title\">This Mac is ready</h3> <!-- WHICH IDENTITY IT SIGNED IN WITH, READ OFF THE MAC (§61.1). \"Use the same account\" is advice nobody can follow, because the one thing the user does not know is which one they used — that is the CEO's own account of the evening. This names it. **FIRST, AND IN BOLD** — Urban's G14. It was the third paragraph, under the machine name, set in --ink-soft with the account given no weight at all and visually identical to the paragraphs either side of it (his frame 02). Two screens later the same account IS set in <strong> (his frame 04). *\"That asymmetry is backwards: the screen that names the account first is the one that whispers it ... it is the thing that decides whether this works and the machine name is not.\"* AND THE PARAGRAPH BELOW STILL READS RIGHT, which is why the account went ABOVE the name rather than the name below it: \"That is this Mac's name on your own Tailscale network\" points at the line before it, so the name has to stay immediately in front of it. Heading, account, name, what the name is — each sentence next to the thing it is about. --> <p class=\"overlay-note\" id=\"phone-ts-account\"></p> <p class=\"phone-tailnet-name\" id=\"phone-ts-name\"></p> <p class=\"overlay-note\">That is this Mac's name on your own Tailscale network. Only devices signed in to your Tailscale account can reach it and no port on this Mac is open to the internet.</p> <!-- AND THE WATCH LIVES HERE TOO, not only on the phone step. MEASURED: the pairing window is 60 s (PAIRING_WINDOW_MS) and the join grace is 60 s and the watch starts strictly AFTER the window opens — so on the phone step alone the mismatch sentence could never be reached at all: by the time it was due, the code had expired and the block was hidden. Installing Tailscale on a phone and signing in takes minutes, not seconds, so this screen — the one the user is returned to when the code runs out — is where the sentence has to be able to appear. --> <p class=\"overlay-note\" id=\"phone-ts-peer-ready\" role=\"status\"></p> <div class=\"desk-card-actions\"> <button id=\"phone-ts-start\" class=\"desk-btn desk-btn--confirm\" type=\"button\">Set my phone up</button> </div> </div> <!-- SCREEN 8 — THE ALARM BUTTON, ANSWERED. Ray's nightly .8 walk in the test VM, defect 1 (HIGH): pressing \"They do not match\" on the phone dropped the credential and the sheet in front of the person did not change at all. The Mac went on showing the pairing card, with the six words under it, while it had already forgotten the phone — and, until the commit this screen arrives in, while it was still answering on 8443. *\"He has no way to know the Mac heard him.\"* THE SIX WORDS EXIST FOR EXACTLY ONE SCENARIO: something other than his Mac on the other end. A Mac that says nothing when the alarm is pressed teaches him the check is ceremonial, which is worse than not asking at all. IT OUTRANKS EVERY OTHER SCREEN while it is true — see render(). What is true at that moment is not \"This Mac is ready\", even though the tailnet is; the ready screen would be the sheet forgetting the thing that just happened. AND IT HAS THE ONE CONTROL THAT LEAVES IT, which is also the only thing left to do: start again, from a Mac he now trusts. Close is in the footer as it is on every screen. The Mac cannot clear this by itself — nothing else changes it, so nothing else may. --> <div id=\"phone-rejected\" hidden> <h3 class=\"phone-step-title\">I stopped</h3> <p class=\"overlay-note\" id=\"phone-rejected-note\" role=\"status\"></p> <div class=\"desk-card-actions\"> <button id=\"phone-rejected-again\" class=\"desk-btn desk-btn--confirm\" type=\"button\">Set my phone up again</button> </div> </div> <!-- WHAT THE MAC IS DOING, OR WHY IT COULD NOT — OUTSIDE EVERY STATE BLOCK, WHICH IS A MOVE THIS CHANGE FORCED. It lived inside \"#phone-pairing\", which is hidden on five of the six screens. That was survivable while \"Set my phone up\" was pressed on a screen whose own failure mode was a certificate this Mac makes for itself and can hardly fail to make. It is not survivable now: with one path, \"phone_begin_pairing\" fails whenever Tailscale will not issue a certificate for this Mac and that failure is read on \"This Mac is ready\" — a screen that would have shown the sentence to nobody. \"Making a certificate for your phone…\" had the same problem pointing the other way and so did the sentence \"Get Tailscale\" shows when the Mac cannot open a link. The SOCKET DUMP that used to sit beside it is still gone — Urban's G5, *\"the one thing on this flow that looks like a debug log that shipped ... deletion is the change I want most on this screen\"*. The addresses are still printed to the log at every start, which is where a diagnosis is read from. --> <p class=\"overlay-note\" id=\"phone-message\" role=\"status\"></p> </div> <!-- ONE CLOSE, OUTSIDE THE THREE STATES AND ALWAYS VISIBLE. The first version of this sheet had three, one inside each state block and ui/tests/escape.js refused it on the spot: data-dismiss names ONE control, the document-level Escape handler clicks it and a button hidden with its block does nothing at all. Two of the three states could not be dismissed from the keyboard. One button that is always on screen is both the simpler markup and the only shape that can satisfy the contract. **\"ALWAYS VISIBLE\" WAS A CLAIM ABOUT THE MARKUP AND NOT ABOUT THE SCREEN, AND A PERSON FOUND THE DIFFERENCE.** One Close outside the three states is what makes it always RENDERED; it is .phone-actions below that makes it always SEEN. With a code live at 1024x700 the panel's content is 1196px in a 590px scrollport and this row sat 445px below the window's bottom edge while the six-words note three screens above it read *\"press Close and tell me\"*. The row is now pinned to the bottom of the scrollport with position:sticky, so the how-to scrolls under it and the way out does not leave. AND THE PAIRING SCREEN'S TWO CONTROLS JOIN IT, for the same reason and in one row: two separately-pinned rows would overlap. They are hidden with the screen they belong to — by their own hidden attribute, set in render() from the same condition that shows the pairing block, because a display:none button contributes no flex gap and the row collapses to Close alone. Close stays LAST, which is where the copy points. --> <div class=\"desk-card-actions phone-actions\"> <button id=\"phone-refresh\" class=\"desk-btn desk-btn--confirm\" type=\"button\" hidden>Show me another code</button> <button id=\"phone-pairing-back\" class=\"desk-btn\" type=\"button\" hidden>Stop and go back</button> <button id=\"phone-close\" class=\"desk-btn\" type=\"button\">Close</button> </div> </div>",
    "c": "FRAGMENT",
    "why": "Composite markup for the phone sheet, including managed Connect and the optional Tailscale flow. This literal is parsed as HTML, never rendered as one sentence. Connect setup has #phone-connect-start in the same view; enabled and reconnecting states have #phone-connect-disable, and a saved paired phone has #phone-forget. A phone that reached this Mac and waits for the press (Sage's pairing review F1) has #phone-mac-match and #phone-mac-mismatch beside its six words; the pairing screen's note names both, and they are the controls on the card the phone reaches. The persistent #phone-close dismisses every state. ui/tests/phone.js and affordances.js exercise these controls through the visible sheet; contrast.js separately opens managed setup, pairing and recovery alongside the Tailscale surfaces."
  },
  {
    "s": "Forgetting it here stops this Mac answering it and deletes the keys. This phone was paired by an older version of RichOS, which connected a way this one does not use. Pair it again to keep using it. If that older version put a RichOS profile on the phone, you can remove it in the phone's own settings; nothing RichOS does now needs one.",
    "c": "INFORMATIONAL",
    "why": "The paired card's forget note for a record an older build wrote, when RichOS had a second way to pair (CEO §61 removed it). It says what to do — pair the phone again — and, because a cleanup the user has to know about is a cleanup that does not happen, that the older build may have left a profile on the phone. It is INFORMATIONAL rather than ACTIONABLE because the thing to act on is the phone, not this window; the control in the same view is `#phone-forget`, which the card is about. `ui/tests/phone.js` check 9b walks it against the record, on the first open and on a reopen, which is where the defect it replaced lived."
  },
  {
    "s": "Getting this Mac ready…",
    "c": "INFORMATIONAL",
    "why": "What `Set my phone up` says while the Mac mints its keys and asks Tailscale for a certificate. It replaced *\"Making a certificate for your phone…\"*, which described work the removed path did — nothing is made FOR the phone on this one. There is nothing to act on while it is on screen; the controls that produced it are disabled for its lifetime."
  },
  {
    "s": "You can use this anywhere your phone has a signal. Both devices have to be signed in to Tailscale for it to connect, wherever you are.",
    "c": "INFORMATIONAL",
    "why": "The paired card's one condition: both devices signed in to Tailscale. It used to end *\"— at home too\"*, which read as a carve-out from a second path that no longer exists (CEO §61); the condition is not about where the user is standing. Shown only for a phone the record says paired over the tailnet, which is `ui/tests/phone.js` check 9b's `limit` column."
  },
  // Managed Connect states and the bounded backend failures they can surface.
  {
    "s": "Connect identity generation failed",
    "c": "NOT-RENDERED",
    "why": "Internal Crypto detail. The Connect commands call PhoneError::ceo_sentence(), which replaces this text with the already-classified key-generation sentence. It is never copied to the webview."
  },
  {
    "s": "Connect identity is unreadable",
    "c": "NOT-RENDERED",
    "why": "Internal Crypto detail. The Connect commands call PhoneError::ceo_sentence(), which replaces this text with the already-classified key-generation sentence. It is never copied to the webview."
  },
  {
    "s": "Connect is off on this Mac. Its remote address is being removed.",
    "c": "INFORMATIONAL",
    "why": "Durable local disable has completed and remote cleanup is automatic; no additional user action is requested."
  },
  {
    "s": "Connect signing failed",
    "c": "NOT-RENDERED",
    "why": "Internal Crypto detail. The Connect commands call PhoneError::ceo_sentence(), which replaces this text with the already-classified key-generation sentence. It is never copied to the webview."
  },
  {
    "s": "Connecting this Mac…",
    "c": "INFORMATIONAL",
    "why": "Progress of the supervised connector, not a request to configure a vendor account."
  },
  {
    "s": "Forgetting this phone removes its access immediately. You can pair it again with a new code.",
    "c": "INFORMATIONAL",
    "why": "Explains the effect of the adjacent Forget this phone control, without asking for revocation."
  },
  {
    "s": "Keep talking to Rich when you are away from your Mac.",
    "c": "INFORMATIONAL",
    "why": "Describes the phone feature; setup and paired state controls are separately classified and tested."
  },
  {
    "s": "Reconnecting this Mac. Your phone keeps unsent messages until it can reach RichOS again.",
    "c": "INFORMATIONAL",
    "why": "Automatic retry progress and retained-work reassurance. Disable and Forget remain available but are not required to recover."
  },
  {
    "s": "RichConnect for RichOS could not be reached. Your conversations are kept on your devices. Try again shortly.",
    "c": "ACTIONABLE",
    "control": "#phone-connect-start",
    "fixture": "connect-unavailable",
    "why": "Setup failed; the same-view Set up RichConnect for RichOS button is re-enabled for retry after the request completes. The fixture drives the rejection through the real button handler."
  },
  {
    "s": "RichConnect for RichOS returned an invalid Mac address. Try again later.",
    "c": "ACTIONABLE",
    "control": "#phone-connect-start",
    "fixture": "connect-address-invalid",
    "why": "Setup failed; the same-view Set up RichConnect for RichOS button is re-enabled for retry after the request completes. The fixture drives the rejection through the real button handler."
  },
  {
    "s": "RichConnect for RichOS returned an invalid connection credential.",
    "c": "ACTIONABLE",
    "control": "#phone-connect-start",
    "fixture": "connect-credential-invalid",
    "why": "Setup failed; the same-view Set up RichConnect for RichOS button is re-enabled for retry after the request completes. The fixture drives the rejection through the real button handler."
  },
  {
    "s": "The saved setup of RichConnect for RichOS is unreadable. Whoever set RichOS up needs to recover it.",
    "c": "NEEDS-SOMEONE-ELSE",
    "party": true,
    "fixture": "connect-setup-unreadable",
    "why": "Names the person who can perform this repair. The UI does not offer destructive credential/history resets or pretend retry alone repairs it. The real Connect error renderer is exercised with a rejected command."
  },
  {
    "s": "First, set up this RichOS app on your Mac. Then pair your phone with it.",
    "c": "ACTIONABLE",
    "control": "#phone-connect-start",
    "fixture": "connect-setup",
    "why": "The setup instruction and the actual setup control are in the same Connect panel."
  },
  {
    "s": "This Mac already has a phone paired through Tailscale. Forget that phone before changing its connection.",
    "c": "ACTIONABLE",
    "control": "#phone-forget",
    "fixture": null,
    "why": "Protects the existing phone from implicit replacement. The paired phone card offers Forget this phone in the same view; phone.js tests exercise its revocation flow. This backend guard also handles a pairing that raced setup."
  },
  {
    "s": "This Mac is connected.",
    "c": "INFORMATIONAL",
    "why": "Reports connector readiness. No human step is missing from this state."
  },
  {
    "s": "This RichOS build is missing its Connect helper. Whoever set RichOS up needs to install a complete build.",
    "c": "NEEDS-SOMEONE-ELSE",
    "party": true,
    "fixture": "connect-helper-missing",
    "why": "Names the person who can perform this repair. The UI does not offer destructive credential/history resets or pretend retry alone repairs it. The real Connect error renderer is exercised with a rejected command."
  },
  {
    "s": "Unknown Connect action",
    "c": "UNREACHABLE",
    "why": "Developer guard on the hard-coded signed control route table. No UI command supplies a method or path; all shipped callers use one of the accepted routes."
  },
  {
    "s": "{\"awaiting_mac_confirmation\":true,\"reason\":\"Press They match on your Mac.\"}",
    "c": "NOT-RENDERED",
    "why": "The phone channel's 409 body for an authenticated device nobody has confirmed on this Mac yet (Sage's pairing review F1; `routes::AWAITING_MAC_BODY`). It is bytes on the wire to the phone, never drawn in this Mac's webview: the phone reads the flag and shows its own waiting screen, and the Mac's sheet carries its own sentence and the two buttons (#phone-mac-match, #phone-mac-mismatch)."
  },
  {
    "s": "Your Mac could not save the delivery receipt. Your text is still on your phone.",
    "c": "INFORMATIONAL",
    "why": "The authenticated phone API reports a retryable storage failure. The existing phone queue retains the message and retries; this does not ask the person to resend it."
  },
  {
    "s": "Your Mac's message recovery history exceeds its safe limit. Whoever set RichOS up needs to recover it.",
    "c": "NEEDS-SOMEONE-ELSE",
    "party": true,
    "fixture": "connect-history-full",
    "why": "Names the person who can perform this repair. The UI does not offer destructive credential/history resets or pretend retry alone repairs it. The real Connect error renderer is exercised with a rejected command."
  },
  {
    "s": "Your Mac's message recovery history is unreadable. Whoever set RichOS up needs to recover it.",
    "c": "NEEDS-SOMEONE-ELSE",
    "party": true,
    "fixture": "connect-history-unreadable",
    "why": "Names the person who can perform this repair. The UI does not offer destructive credential/history resets or pretend retry alone repairs it. The real Connect error renderer is exercised with a rejected command."
  },
  // Non-blocking questions, round 13.
  {"s":"Change your answer before Rich receives it.","c":"ACTIONABLE","control":".question-option","fixture":"question-edit","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"Copy saved answer","c":"CONTROL","why":"Label of the inline question control, not a separate state."},
  {"s":"It reaches Rich when his current reply ends","c":"INFORMATIONAL","why":"The accepted answer waits for the active turn boundary; no extra permission or send is required."},
  {"s":"Jump to the oldest open question (⌘J)","c":"CONTROL","why":"Label of the inline question control, not a separate state."},
  {"s":"Missing question scope","c":"NOT-RENDERED","why":"Internal command/server validation or fallback implementation diagnostic. Question UI renders its own saved-answer recovery wording; this literal is not a desktop instruction."},
  {"s":"Oldest open question","c":"CONTROL","why":"Label of the inline question control, not a separate state."},
  {"s":"On its way to Rich","c":"INFORMATIONAL","why":"The app has saved the answer and owns delivery."},
  {"s":"Question answers are unavailable.","c":"NOT-RENDERED","why":"Internal command/server validation or fallback implementation diagnostic. Question UI renders its own saved-answer recovery wording; this literal is not a desktop instruction."},
  {"s":"Question receipts are unavailable.","c":"NOT-RENDERED","why":"Internal command/server validation or fallback implementation diagnostic. Question UI renders its own saved-answer recovery wording; this literal is not a desktop instruction."},
  {"s":"Question tool server: {error}","c":"NOT-RENDERED","why":"Internal command/server validation or fallback implementation diagnostic. Question UI renders its own saved-answer recovery wording; this literal is not a desktop instruction."},
  {"s":"Retry saved answer","c":"CONTROL","why":"Label of the inline question control, not a separate state."},
  {"s":"Rich has your answer","c":"INFORMATIONAL","why":"The durable receiving input has been handed off."},
  {"s":"Rich no longer needs this.","c":"INFORMATIONAL","why":"The asker withdrew the question; there is nothing left to answer. The asker's own note stays in the record, never on the card (nightly 66: it carried a card id)."},
  {"s":"Saving your answer…","c":"INFORMATIONAL","why":"The current submission is in progress; duplicate submission is prevented."},
  {"s":"This job stopped before Rich got your answer.","c":"INFORMATIONAL","why":"The job ended (his Stop, or its second failed delivery try) before any back end took the answer; nothing on this card can send it to that ended job."},
  {"s":"This conversation was deleted. This answer was not sent:","c":"ACTIONABLE","control":".question-recovery button","fixture":"question-deleted","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"This conversation was deleted. Your answer was not sent. You can copy it below.","c":"ACTIONABLE","control":".question-recovery button","fixture":"question-deleted","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"Unknown desktop answer method.","c":"NOT-RENDERED","why":"Internal command/server validation or fallback implementation diagnostic. Question UI renders its own saved-answer recovery wording; this literal is not a desktop instruction."},
  {"s":"Waiting for the remaining answers","c":"INFORMATIONAL","why":"This answer is accepted. Other unresolved cards retain their own answer controls."},
  {"s":"Your answer could not be saved on this Mac. Try again after freeing storage.","c":"ACTIONABLE","control":".question-option","fixture":"question-storage","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"Your answer is saved here and has not been confirmed.","c":"ACTIONABLE","control":".question-controls button","fixture":"question-saved","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"Your saved answer could not be confirmed. Retry it when the connection is available.","c":"ACTIONABLE","control":".question-controls button","fixture":"question-retry","why":"The rendered state retains the adjacent retry, answer or recovery control; the fixture exercises the production renderer."},
  {"s":"Your team recommends","c":"INFORMATIONAL","why":"Attributes an optional recommendation. No option is preselected."},
  {"s":"↑ ↓ move · 1- choose · · Esc back to the composer","c":"FRAGMENT","why":"Part of the inline question renderer, completed by live content. Dedicated card tests exercise the visible controls."},
  // Desktop Claude quota and weekly reset states. The dedicated quota.js suite walks these controls.
  // Fill-first: several Claude accounts in the quota panel.
  // Round 16: the panel rebuilt to the CEO's chosen design (lanes, the one sentence, speed, the switch).
  {"s": "1 agent took .", "c": "INFORMATIONAL", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the fast card's sentence with one agent working: which window rose, from what to what, in how long (quota.js; quota.rs View rises and agentsWorking). It states what happened; nothing to act on. tests/quota.js renders it in both themes with contrast computed."},
  {"s":": show its windows below","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the tail of an account lane's accessible name; clicking the lane shows that account's rulers."},
  {"s":"<b></b> has room: choose <i>switch</i> above and they continue there now.","c":"ACTIONABLE","control":"#quota-verb-switch","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): while agents are paused with another account free, the verb in the sentence above switches them there now. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"<span class=\"quota-lane-note\"><span class=\"quota-lane-pulse\" aria-hidden=\"true\"></span>Claude Code is signing in through your browser. The reading arrives when it is done.</span>","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): an added account's lane while the stock browser sign-in runs; it states what happens next. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"<span>Remove <b></b> from this Mac? Its sign-in here is forgotten; nothing on the account itself changes.</span>","c":"ACTIONABLE","control":"#quota-remove-yes, #quota-remove-no","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): Remove's one inline question, with Remove <label> and Keep it beside it. tests/quota.js renders it in both themes with contrast computed."},
  {"s": "A big rise is expected.", "c": "INFORMATIONAL", "why": "Reports several recent starts that may use quota quickly."},
  {"s":"Add a second Claude account","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the inline Add account form's title when going from one account to two. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Add another Claude account","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the inline Add account form's title with two or more accounts. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Agents hold their place and resume","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hold sentence when every account is used up and no agent is listed."},
  {"s":"At this speed the next check still comes before 100%, so the at .","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): fast usage whose speed does not move the line; states what RichOS does. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"<section class=\"overlay-panel quota-panel\"> <header class=\"quota-heading\"><div><p class=\"quota-eyebrow\">Settings · Technical view</p> <h2 id=\"quota-title\">Claude Code quota</h2> <p id=\"quota-lede\" class=\"quota-lede\">Straight from Claude Code, shared across every app and session on this account.</p></div> <button id=\"quota-close\" type=\"button\" aria-label=\"Close Claude Code quota\">×</button></header> <div class=\"quota-body\"><div class=\"quota-windows-col\"> <div class=\"quota-toolbar\"><span id=\"quota-freshness\">Loading quota…</span> <div class=\"quota-toolbar-actions\"><button id=\"quota-account-start\" class=\"quota-btn quota-btn-quiet\" type=\"button\">+ Add account</button> <button id=\"quota-refresh\" class=\"quota-btn\" type=\"button\"><svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M21 12a9 9 0 1 1-2.64-6.36\"/><path d=\"M21 3v6h-6\"/></svg><span id=\"quota-refresh-label\">Refresh</span></button></div></div> <p id=\"quota-message\" class=\"quota-message\" role=\"status\" hidden></p> <div id=\"quota-lanes\" class=\"quota-lanes\" role=\"list\" aria-label=\"Claude accounts\" hidden></div> <div id=\"quota-account-new\" class=\"quota-addform\" role=\"group\" aria-labelledby=\"quota-addform-title\" hidden> <p id=\"quota-addform-title\" class=\"quota-addform-title\">Add a second Claude account</p> <div id=\"quota-addform-rows\" class=\"quota-addform-rows\"> <label id=\"quota-account-current-row\" class=\"quota-addform-row\"><span>The account signed in now</span> <input id=\"quota-account-current\" type=\"text\" maxlength=\"40\" placeholder=\"A name only you see\"></label> <label class=\"quota-addform-row\"><span>The new account</span> <input id=\"quota-account-label\" type=\"text\" maxlength=\"40\" placeholder=\"A name only you see, like Work\"></label></div> <div class=\"quota-addform-actions\"><button id=\"quota-account-add\" class=\"quota-btn quota-btn-primary\" type=\"button\">Add and sign in</button> <button id=\"quota-account-cancel\" class=\"quota-btn\" type=\"button\">Cancel</button> <span class=\"quota-muted\">Claude Code signs in through your browser.</span></div></div> <p id=\"quota-account-feedback\" class=\"quota-account-feedback\" role=\"status\" aria-live=\"polite\"></p> <div id=\"quota-windows\" aria-label=\"Claude Code quota windows\"></div> <div id=\"quota-empty\" hidden><h3>Nothing to show yet.</h3><p>RichOS asks Claude Code for its own usage figures and shows exactly what comes back. <span id=\"quota-empty-why\">Claude Code has not answered yet.</span> There is no number here: <b>not zero, not full, nothing guessed.</b></p><p id=\"quota-empty-next\">If this stays empty after a refresh, Claude Code may not be signed in on this Mac.</p></div> <p class=\"quota-legend\">The gold bar is what you have used; the tick is how far the clock has run. <b>Bar past the tick means you are spending faster than the window is passing.</b></p> <section id=\"quota-reset-offers\" class=\"quota-reset-offers\" aria-label=\"Weekly quota resets\" hidden><button id=\"quota-usage-open\" class=\"quota-btn\" type=\"button\" title=\"claude.ai/new#settings/usage\">Open Claude Usage</button></section> <p id=\"quota-reset-feedback\" role=\"status\" aria-live=\"polite\"></p> </div><form id=\"quota-policy\" class=\"quota-policy\" novalidate> <h3 id=\"quota-policy-title\">Automatic pause</h3> <div class=\"quota-switch-row\"><button id=\"quota-enabled\" class=\"quota-switch\" type=\"button\" role=\"switch\" aria-checked=\"false\" aria-label=\"Automatically pause Rich’s agents\"></button> <div class=\"quota-switch-label\"><span id=\"quota-sentence-lead\">Pause Rich’s agents once the five-hour window passes</span> <label class=\"quota-threshold\"><span class=\"sr-only\">Pause threshold, percent used</span><input id=\"quota-threshold\" inputmode=\"numeric\" type=\"text\" maxlength=\"3\" value=\"93\" aria-describedby=\"quota-validation\">% used</label><span id=\"quota-sentence-end\"><span class=\"quota-muted\">, unless the reset is under 20 minutes away.</span></span> <div id=\"quota-verbs\" class=\"quota-opts\" role=\"radiogroup\" aria-label=\"What happens at the line\" hidden> <button id=\"quota-verb-pause\" class=\"quota-opt\" type=\"button\" role=\"radio\" data-act=\"pause\" aria-checked=\"true\"><span class=\"quota-radio\" aria-hidden=\"true\"></span><span>pause Rich’s agents</span></button> <button id=\"quota-verb-switch\" class=\"quota-opt\" type=\"button\" role=\"radio\" data-act=\"switch\" aria-checked=\"false\"><span class=\"quota-radio\" aria-hidden=\"true\"></span><span id=\"quota-verb-switch-text\">switch to the next account</span></button></div> <span id=\"quota-sentence-tail\" class=\"quota-sentence-tail\" hidden>unless the reset is under 20 minutes away.</span> <p id=\"quota-hint\" class=\"quota-hint\" hidden></p> <div id=\"quota-draft-actions\" hidden><button id=\"quota-save\" class=\"quota-btn quota-btn-primary\" type=\"submit\">Save</button> <button id=\"quota-keep\" class=\"quota-btn\" type=\"button\">Keep 93%</button></div> <p id=\"quota-validation\" role=\"status\" hidden></p> </div></div> <p id=\"quota-save-status\" role=\"status\" aria-live=\"polite\" hidden></p> <div id=\"quota-fable-card\" class=\"quota-status-card\" hidden> <h4 id=\"quota-fable-title\"></h4> <p id=\"quota-fable-detail\" class=\"quota-muted\"></p> <button id=\"quota-fable-settings\" type=\"button\" class=\"quota-btn quota-btn-quiet\">Change in Settings</button> </div> <div id=\"quota-status-card\" class=\"quota-status-card\"> <h4 id=\"quota-hold-status\">Loading pause status…</h4> <div id=\"quota-hold-detail\" class=\"quota-hold-detail\"></div><ul id=\"quota-held\" aria-label=\"Observed pauses\"></ul> <div class=\"quota-status-actions\"><button id=\"quota-hold-refresh\" type=\"button\" class=\"quota-btn\" hidden>Refresh now</button> <button id=\"quota-release\" type=\"button\" class=\"quota-btn\" hidden>Let them continue now</button></div> </div> <div id=\"quota-boundary-one\" class=\"quota-boundary\"><p><b>A pause is not a stop.</b> Each agent finishes the step it is on, then waits before the next, keeping its place and everything it knows. Because a step is allowed to finish, usage can climb a little past the line.</p> <p>Your conversation with Rich is never paused. Neither is any Claude Code you run outside RichOS.</p></div> <div id=\"quota-boundary-many\" class=\"quota-boundary\" hidden><p><b>A pause is not a stop; a switch is not a restart.</b> Paused, an agent keeps its place and waits; switched, its next step runs on the next account with everything carried over.</p> <p>Rich switches at the weekly line whatever you choose here. If every account is used up, work waits for the soonest reset.</p></div> </form></div></section>","c":"NOT-RENDERED","why":"HTML scaffold assigned to innerHTML, never displayed as one raw string. The quota.js suite walks the rendered panel, its controls and both themes; the individually emitted state sentences are classified separately."},
  {"s":"<b></b> The figures below are from ago and may have moved on.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `refresh-failed` notice, also said for a null answer over earlier figures. Refresh sits in the same reading line and the notice's own tail says so."},
  {"s":"<span class=\"quota-muted\">, unless the reset is under 20 minutes away.</span>","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the end of the one-account sentence, set as markup after the threshold field."},
  {"s":"Change the number to move the line.","c":"ACTIONABLE","control":"#quota-threshold","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the one-account hint while the pause is on; the threshold field it names is beside it and enabled."},
  {"s":"Claude Code answered without its usage figures just now.","c":"INFORMATIONAL","why":"Walk of nightly 36, D1 (docs/verification/2026-10-05-nightly-36-candidate-walk.md): the head of the notice for a null answer over earlier figures. Refresh is in the same reading line."},
  {"s":"Claude Code answered without its usage figures this time.","c":"INFORMATIONAL","why":"Explains why the panel has no usage figures yet."},
  {"s":"Claude Code has not answered yet.","c":"INFORMATIONAL","why":"Reports that the panel is waiting for its first usage answer."},
  {"s":"Holding since .","c":"ACTIONABLE","control":"#quota-release","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `holding` card's head; Let them continue now is on the card."},
  {"s":"No current reading, so nothing is held.","c":"INFORMATIONAL","why":"Walk of nightly 36, D1 (docs/verification/2026-10-05-nightly-36-candidate-walk.md): the card when a check came back with no figures. Nothing is held; Refresh now is on the card for whoever wants a reading sooner."},
  {"s":"Off: the line is only drawn, not enforced.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the one-account hint while the pause is off; the switch beside the sentence turns it on."},
  {"s":"Pause Rich’s agents once the five-hour window passes","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the head of the one-account sentence, before the threshold field."},
  {"s":"Releasing: the reset is away.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `releasing` card's head; the pause lifts by itself."},
  {"s": "RichOS again in .", "c": "FRAGMENT", "why": "Sets the next shared provider check time in the refusal notice."},
  {"s":"RichOS asks again in <span class=\"quota-keep\">.</span>","c":"INFORMATIONAL","why":"Walk of nightly 36, D1 (docs/verification/2026-10-05-nightly-36-candidate-walk.md): when the next check comes, on the card with no reading. The span keeps its last two words together (quota-keep)."},
  {"s":"RichOS asks again in .","c":"INFORMATIONAL","why":"Shows the next eligible provider request in the empty quota panel."},
  {"s":"RichOS tries again in .","c":"INFORMATIONAL","why":"When the automatic check runs again after a failure with no figures to show."},
  {"s":"Straight from Claude Code, shared across every app and session on this account.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the sheet's lede with one account. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"The account in use","c":"FRAGMENT","why":"The account's name when none is known, inside the card's sentence."},
  {"s":"Under 20 minutes to go, so the pause lifts: <b> picking up exactly where stopped.</b> The window resets at .","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `releasing` card's body; the agents continue by themselves."},
  {"s":"Weekly · per model","c":"FRAGMENT","why":"The label of the absent model-weekly row (round 16 names the model it drew; the app cannot know which is missing)."},
  {"s":"the one the pause watches","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the one-account hero heading's sub-label."},
  {"s": "window is at <b> used</b>, past your % line.", "c": "INFORMATIONAL", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `holding` card's body; Let them continue now is on the card."},
  {"s": "It resumes at <b></b> if the account stays under 100%; otherwise at the reset", "c": "INFORMATIONAL", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `holding` card's body; Let them continue now is on the card. Since 2026-10-29 (Rich's decision after Work's 09:50Z limit, quota/stagger.rs) held agents resume one at a time inside the last 20 minutes, only while the speed before the pause keeps the account under 100% at the reset; the rest at the reset. Nothing to do: it says when and how they resume."},
  {"s": "They resume one at a time from <b></b>, never past 100%; the rest at the reset", "c": "INFORMATIONAL", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `holding` card's body; Let them continue now is on the card. Since 2026-10-29 (Rich's decision after Work's 09:50Z limit, quota/stagger.rs) held agents resume one at a time inside the last 20 minutes, only while the speed before the pause keeps the account under 100% at the reset; the rest at the reset. Nothing to do: it says when and how they resume."},
  {"s": "or sooner if a fresh reading is back under the line.", "c": "FRAGMENT", "why": "The tail of the `holding` card's resume sentence with one account (quota.js renderStatus)."},
  {"s":": not reported by Claude Code for this account","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the `one-window` absent row. It reports what Claude Code supplied; nothing to change here."},
  {"s":"Automatic pause is off, so nothing acts before it reaches 100%.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): fast usage with one account and the automatic pause off; the switch beside it turns it on. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Automatic pause or switch","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the decision's title with two or more accounts. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Automatic pause or switch at the line","c":"CONTROL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the accessible name of the one switch with two or more accounts."},
  {"s":"Automatically pause Rich’s agents","c":"CONTROL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the accessible name of the one switch with one account (round 14's)."},
  {"s":"Claude Code opened its sign-in page in your browser. Finish there; the reading arrives here.","c":"ACTIONABLE","control":"#quota-refresh","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): Add account started the stock browser sign-in for the new folder; Refresh in the same panel reads it once it is done (the panel also re-reads when the sign-in ends). tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Usage unknown for .","c":"ACTIONABLE","control":"#quota-hold-refresh","fixture":null,"why":"A limit held the team while an alternative has no reading. The quota sheet offers Refresh now. tests/quota.js checks the button beside this heading."},
  {"s":"Work is on hold until a Claude account has room.","c":"INFORMATIONAL","why":"The hold continues while an account has no reading. The heading names the account and offers a refresh."},
  {"s":"Checking usage for .","c":"INFORMATIONAL","why":"The current conversation’s quota status while RichOS checks an unread alternative after a usage limit. It clears when the check ends."},
  {"s":"Every account is used up.","c":"ACTIONABLE","control":"#quota-account-start","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hold until the soonest reset; adding an account is the way out (round 16 NOTES.md), and + Add account is in the same panel. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"In use: , since .","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card after a switch: which account is in use and since when. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"No other account has room right now, so Rich would pause instead.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): Switch chosen with no account to switch to; states what happens. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"No other account has room right now, so at the line Rich pauses.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card after a switch with no next account; states what happens. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Off: nothing happens at %; the line is only drawn.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hint beside the dimmed verbs while the one switch is off; the switch is beside it. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Off. Nothing is paused.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card while the one switch is off with two or more accounts; the switch is above it. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"On. Nothing is waiting.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card with Pause chosen and the switch on; the switch is above it. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"On. Rich switches at the line.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card with Switch chosen and the switch on; the switch is above it. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"Once five-hour window passes","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the head of the one sentence with two or more accounts, around the account's label and the threshold field."},
  {"s":"Rich switched from <b></b> ago . Every agent’s next step ran on ; nothing restarted.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card after a switch: from where, how long ago, why. tests/quota.js renders it in both themes with contrast computed."},
  {"s": "Several agents started at once. The at until a jump is measured.", "c": "FRAGMENT", "why": "The fast-use panel inserts the current pause points."},
  {"s":"Straight from Claude Code, for each account signed in on this Mac.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the sheet's lede with two or more accounts. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"The moved to to leave room before 100%.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): fast usage: the moved lines and their way back. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"The weekly switch ; the five-hour line is off, so nothing acts there.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): fast usage with the switch off and two accounts; the switch is above it. tests/quota.js renders it in both themes with contrast computed."},
  {"s": "Usage is fast.", "c": "INFORMATIONAL", "why": "Reports a measured increase in quota use."},
  {"s":"When reaches its line, the next is <b></b>.","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the card after a switch, naming the next account."},
  {"s": "agents reading at once took .", "c": "INFORMATIONAL", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the fast card's sentence with several agents working: how many, which window rose, from what to what, in how long (quota.js; quota.rs View rises and agentsWorking). It states what happened; nothing to act on. tests/quota.js renders it in both themes with contrast computed."},
  {"s": "from % to % in", "c": "FRAGMENT", "why": "Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the rise inside the fast card's sentence (quota.js span), never shown alone; the whole sentence is classified as information."},
  {"s":"at % of its five-hour window","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): why the last switch happened."},
  {"s":"at % of its week","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): why the last switch happened."},
  {"s":"at % · was %","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): a ruler line's label while usage is fast: the moved point and the normal one."},
  {"s":"at <b></b>, when window resets, the soonest.","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the end of the every-account-used-up hold sentence."},
  {"s":"button, input, [tabindex='0']","c":"NOT-RENDERED","why":"A CSS selector for the sheet's focus trap, never displayed."},
  {"s":"button, a[href], input, select, textarea, [tabindex]:not([tabindex=\"-1\"])","c":"NOT-RENDERED","why":"A CSS selector main.js's Tab handler uses to find the focusable controls on a modal question's sheet (D22), never displayed."},
  {"s": "checks every 5 min", "c": "INFORMATIONAL", "why": "Shows the shared provider read interval."},
  {"s":"checks every 1 min","c":"INFORMATIONAL","why":"Reports the shared provider interval during high and fast usage."},
  {"s":"Last reading (stale)","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the reading line's stale form, \"Last reading 47 min ago — stale\"; Refresh sits beside it in the same line."},
  {"s":"under a minute","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): a span shorter than a minute, as round 16's fmtDur writes it (\"Checked under a minute ago\")."},
  {"s":"every account used up","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Settings row's quota summary while every account is used up."},
  {"s":"five-hour window is at . Agents pause the moment it passes <b>%</b>, unless the reset is under 20 minutes away. Then it is not worth stopping.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Pause card's body after the account's label. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"five-hour window is at . At <b>%</b>, every agent’s next step runs on <b></b>, the account whose week ends soonest. Rich says so in the conversation. Nothing stops.","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Switch card's body after the account's label. tests/quota.js renders it in both themes with contrast computed."},
  {"s":"in use: the one the % line watches","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hero heading's note for the account in use."},
  {"s":"is filling about % a minute.","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the measured speed on the fast card."},
  {"s":"next: takes over when reaches its line","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hero heading's note for the next account."},
  {"s":"not read yet","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): a five-hour figure not read yet on the card."},
  {"s":"pause off · %","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the one-account ruler label while the pause is off (round 14's)."},
  {"s":"quota-btn quota-btn-quiet quota-lane-remove","c":"NOT-RENDERED","why":"A class list for the lane's Remove button, never displayed."},
  {"s":"removed from this Mac. Sign in again to add it back.","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): follows the removed account's label."},
  {"s":"In use now: <b></b>.","c":"FRAGMENT","why":"Feedback item 8 (the CEO 2026-10-06, richos-hq docs/ceo-input/2026-10-06_01/feedback.md), in round 18's words (richos-hq design/mockups/rounds/round-18/): the line above the lanes opens with the account in use now. Its control, Use this one now on every other account with room, is in the same lanes; tests/quota.js item 8 renders it in both themes with contrast computed."},
  {"s":"Next: <b></b>, whose week is fresh again soonest.","c":"FRAGMENT","why":"Feedback item 8: the line's second sentence, the account Rich switches to next (claude_accounts.rs next_account, plan §15.1)."},
  {"s":"No other account has room right now.","c":"FRAGMENT","why":"Feedback item 8: the line's second sentence when no other account has room; nothing to do, each comes back at its reset, which its lane shows."},
  {"s":"Rich now uses .","c":"FRAGMENT","why":"Feedback item 8, round 18's confirmation after Use this one now, said in passing; the sentence that follows says what happens next. Asks nothing."},
  {"s":"has already used % of its week, so Rich will switch again when it reaches 99%.","c":"FRAGMENT","why":"Feedback item 8, round 18's confirmation when the picked account is at 90% of its week or more (the CEO's own test, the 97% account): says when the automatic switch follows."},
  {"s":"Use this one now","c":"CONTROL","why":"Feedback item 8, round 18's words: the lane button that puts that account in use now (claude_account_use_first). Shown on every other account with a reading and room."},
  {"s":"quota-btn quota-btn-quiet quota-lane-first","c":"NOT-RENDERED","why":"A class list for the lane's Use this one now button (feedback item 8), never displayed."},
  {"s":"% weekly used","c":"FRAGMENT","why":"The CEO 2026-10-06 (richos-hq docs/ceo-input/2026-10-06_02/feedback.md): the Settings row's quota summary with one account now names the WEEKLY window, the one the 99% switch watches; follows the rounded figure. tests/quota.js renders it."},
  {"s":"stays idle until week reaches %.","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Pause card naming when the next account takes over."},
  {"s":"has already used % of its week, so Rich will switch again when it reaches %.","c":"FRAGMENT","why":"The quota sheet names the current account and its measured weekly line after a manual switch."},
  {"s":"switch to <b></b>, the next account","c":"CONTROL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Switch verb inside the one sentence; tests/quota.js chooses it."},
  {"s":"switch to the next account <span class=\"quota-muted\">(none has room now)</span>","c":"CONTROL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the Switch verb when no account has room."},
  {"s":"switches at %","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the weekly row's switch point with two or more accounts."},
  {"s":"used up, usable again","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): the hero heading's note for a used-up account."},
  {"s":"when it reached a usage limit","c":"FRAGMENT","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): why the last switch happened."},
  {"s": "Account 1 signs in from the main sign-in.", "c": "UNREACHABLE", "why": "claude_account_sign_in refuses Account 1 by id. The quota panel draws Sign in only on added accounts (quota.js renderAccounts skips id 1), so no control sends it."},
  {"s": "Finish the sign-in in your browser.", "c": "ACTIONABLE", "control": "#quota-refresh", "fixture":null, "why": "Sign in on an added account's row starts the stock browser sign-in; Refresh reads it once it is done. Fill-first (plan richos-hq 2026-10-04 §15): the Claude accounts section of the quota panel. quota.js renders it in both themes with contrast computed."},
  {"s": "· usable again", "c": "FRAGMENT", "why": "Appended to an account row's figures while the account is past its check point or refused by a limit, before the time it can be used again. The whole line is INFORMATIONAL: it states figures and a time and asks nothing."},
  {"s": "Usage limit reached", "c": "INFORMATIONAL", "why": "An account row with no figures that a usage limit refused, followed by the time it can be used again. Fill-first (plan richos-hq 2026-10-04 §15): the Claude accounts section of the quota panel. quota.js renders it in both themes with contrast computed."},
  {"s": "No allowance reported.", "c": "INFORMATIONAL", "why": "An added account that was read but reported no window. States the fact only. Fill-first (plan richos-hq 2026-10-04 §15): the Claude accounts section of the quota panel. quota.js renders it in both themes with contrast computed."},
  {"s": "Signed in. Reading its allowance…", "c": "INFORMATIONAL", "why": "The added account's sign-in ended connected; the panel re-reads it at once. Fill-first (plan richos-hq 2026-10-04 §15): the Claude accounts section of the quota panel. quota.js renders it in both themes with contrast computed."},
  {"s": "That change could not be made. Nothing changed.", "c": "INFORMATIONAL", "why": "Add, Remove or the Pause/Switch setting failed without a sentence of its own. States the outcome; the controls stay in the same panel. Fill-first (plan richos-hq 2026-10-04 §15): the Claude accounts section of the quota panel. quota.js renders it in both themes with contrast computed."},
  {"s":"Allow Rich to use one “” reset automatically when weekly usage reaches 99%? This approval is only for this offer, expires with it and can be revoked before use. Using a reset cannot be undone.","c":"ACTIONABLE","control":"#quota-reset-confirm","fixture":null,"why":"The reset confirmation offers Approve one automatic reset and Keep unapproved together. quota.js proves no approval is saved before confirmation."},
  {"s":"Allow Rich to use this reset…","c":"CONTROL","why":"The label names an interactive control in the quota panel or its Settings entry; quota.js exercises the corresponding flow."},
  {"s":"Anthropic did not use the reset. The approval has ended.","c":"INFORMATIONAL","why":"Reports the result of an already completed reset decision. No additional reset is implied or requested."},
  {"s":"Anthropic reports this reset was already used.","c":"INFORMATIONAL","why":"Reports the result of an already completed reset decision. No additional reset is implied or requested."},
  {"s":"Anthropic requires an exhausted limit for this offer; it may not be usable at 99%.","c":"INFORMATIONAL","why":"Reports the scope or availability supplied by the provider. This is not a request to change the five-hour pause policy or create a reset offer."},
  {"s":"Approve in advance to let Rich use one reset at 99% weekly usage. RichOS checks for offers every four hours.","c":"ACTIONABLE","control":"#quota-reset-offers button","fixture":null,"why":"An offer has an approval control and a separate confirmation. A saved approval has a revoke control. The quota suite checks both."},
  {"s":"Approve one automatic reset","c":"CONTROL","why":"The label names an interactive control in the quota panel or its Settings entry; quota.js exercises the corresponding flow."},
  {"s":"Approved and ready · one use at 99% weekly usage. Approval expires with this offer.","c":"ACTIONABLE","control":"#quota-reset-revoke","fixture":null,"why":"The saved one-use approval can be revoked here, including while eligibility is unavailable. quota.js walks approval, reopen and revocation."},
  {"s":"Approved in advance · waiting for a fresh eligibility check.","c":"ACTIONABLE","control":"#quota-reset-revoke","fixture":null,"why":"The saved one-use approval can be revoked here, including while eligibility is unavailable. quota.js walks approval, reopen and revocation."},
  {"s":"Approved in advance. Rich is ready to use one reset at 99% weekly usage.","c":"ACTIONABLE","control":"#quota-reset-revoke","fixture":null,"why":"The saved one-use approval can be revoked here, including while eligibility is unavailable. quota.js walks approval, reopen and revocation."},
  {"s":"Can continue just after when the reset is under 20 minutes away.","c":"ACTIONABLE","control":"#quota-release","fixture":null,"why":"These observed agents can be released through Let them continue now, which explicitly turns pause off. The dark and light quota.js hold fixtures exercise that control."},
  {"s":"Claude Code quota","c":"CONTROL","why":"The label names an interactive control in the quota panel or its Settings entry; quota.js exercises the corresponding flow."},
  {"s":"Claude usage-limit reset","c":"INFORMATIONAL","why":"Reports the scope or availability supplied by the provider. This is not a request to change the five-hour pause policy or create a reset offer."},
  {"s":"Could not change reset approval. Refresh and try again.","c":"ACTIONABLE","control":"#quota-usage-open","fixture":null,"why":"The quota panel exposes Refresh and a direct Open Claude Usage control. The account page remains reachable during a refresh backoff; quota.js proves the opener is a read-only navigation request."},
  {"s":"Could not open Claude Usage. Open claude.ai/new#settings/usage in your browser.","c":"ACTIONABLE","control":"#quota-usage-open","fixture":null,"why":"The quota panel exposes Refresh and a direct Open Claude Usage control. The account page remains reachable during a refresh backoff; quota.js proves the opener is a read-only navigation request."},
  {"s":"Could not read Claude Code quota. Try refreshing again.","c":"ACTIONABLE","control":"#quota-refresh","fixture":null,"why":"Refresh is in the same reading line; Open Claude Usage appears only inside the weekly-reset section, which round 16 does not draw (quota.js renderResets)."},
  {"s":"Could not save. Your previous setting is still active.","c":"ACTIONABLE","control":"#quota-threshold","fixture":null,"why":"The current policy remains editable in the threshold field; Save retries it and Keep discards the draft. quota.js covers invalid values, saving and cancellation."},
  {"s":"Let them continue now","c":"CONTROL","why":"The label names an interactive control in the quota panel or its Settings entry; quota.js exercises the corresponding flow."},
  {"s":"Continuing now turns automatic pause off.","c":"INFORMATIONAL","why":"Describes automatic progress or the effect of a control whose label appears beside it. It asks for no additional user action."},
  {"s":"Live pause details are unavailable.","c":"INFORMATIONAL","why":"Describes automatic progress or the effect of a control whose label appears beside it. It asks for no additional user action."},
  {"s":"last reported · Expires","c":"FRAGMENT","why":"Part of a saved offer's count and expiry. The panel labels the age of the last answer and shows the expiry date."},
  {"s":"Pick a whole number from 1 to 99. It is still % until you save.","c":"ACTIONABLE","control":"#quota-threshold","fixture":null,"why":"The current policy remains editable in the threshold field; Save retries it and Keep discards the draft. quota.js covers invalid values, saving and cancellation."},
  {"s":"Ready to pause","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Technical Settings offers the matching pause switch alongside this state. quota.js changes the switch and checks the resulting state."},
  {"s":"Releasing the pause…","c":"INFORMATIONAL","why":"Describes automatic progress or the effect of a control whose label appears beside it. It asks for no additional user action."},
  {"s":"Reset approval revoked.","c":"INFORMATIONAL","why":"Reports the result of an already completed reset decision. No additional reset is implied or requested."},
  {"s":"Reset outcome unavailable. Check Claude’s Usage page.","c":"ACTIONABLE","control":"#quota-usage-open","fixture":null,"why":"The quota panel exposes Refresh and a direct Open Claude Usage control. The account page remains reachable during a refresh backoff; quota.js proves the opener is a read-only navigation request."},
  {"s":"Reset time unavailable","c":"INFORMATIONAL","why":"Reports the scope or availability supplied by the provider. This is not a request to change the five-hour pause policy or create a reset offer."},
  {"s":"Revoke reset approval","c":"CONTROL","why":"The label names an interactive control in the quota panel or its Settings entry; quota.js exercises the corresponding flow."},
  {"s":"Some files have not reached your Mac yet. They are still on your phone and will be sent again.","c":"NOT-RENDERED","why":"An authenticated phone API delivery response. It is displayed by the phone client, not the desktop webview; retained files retry through the phone delivery path."},
  {"s":"The allowance permits work. Waiting for each pause to clear.","c":"INFORMATIONAL","why":"Describes automatic progress or the effect of a control whose label appears beside it. It asks for no additional user action."},
  {"s":"The five-hour allowance has reached %. Agents will pause when they finish their current step. No pauses observed yet.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"Technical Settings offers the matching pause switch alongside this state. quota.js changes the switch and checks the resulting state."},
  {"s":"The reset outcome is unconfirmed. Automatic retry is blocked. Check Claude’s Usage page before taking further action.","c":"ACTIONABLE","control":"#quota-usage-open","fixture":null,"why":"The quota panel exposes Refresh and a direct Open Claude Usage control. The account page remains reachable during a refresh backoff; quota.js proves the opener is a read-only navigation request."},
  {"s":"These waits have cleared. Work can continue from its saved place.","c":"INFORMATIONAL","why":"Describes automatic progress or the effect of a control whose label appears beside it. It asks for no additional user action."},
  {"s":"This offer does not reset weekly quota.","c":"INFORMATIONAL","why":"Reports the scope or availability supplied by the provider. This is not a request to change the five-hour pause policy or create a reset offer."},
  {"s":"Waiting for a current five-hour reading. Their work is saved.","c":"ACTIONABLE","control":"#quota-release","fixture":null,"why":"These observed agents can be released through Let them continue now, which explicitly turns pause off. The dark and light quota.js hold fixtures exercise that control."},
  {"s":"Waiting for the allowance to refresh. I'll continue automatically when it's available.","c":"INFORMATIONAL","why":"The conversation reports an automatic quota hold. It does not ask a regular user to manage quota; the quota controls are intentionally confined to Technical Settings."},
  {"s":"Waiting for the allowance to refresh. Rich will continue automatically when it's available.","c":"INFORMATIONAL","why":"The conversation reports an automatic quota hold. It does not ask a regular user to manage quota; the quota controls are intentionally confined to Technical Settings."},
  {"s":"Waiting to start an agent","c":"ACTIONABLE","control":"#quota-release","fixture":null,"why":"These observed agents can be released through Let them continue now, which explicitly turns pause off. The dark and light quota.js hold fixtures exercise that control."},
  {"s":"Weekly quota reset","c":"INFORMATIONAL","why":"Reports the scope or availability supplied by the provider. This is not a request to change the five-hour pause policy or create a reset offer."},
  {"s":"Weekly reset availability is unknown.","c":"INFORMATIONAL","why":"The offer check is automatic and the panel can report that no verified answer is available yet."},
  {"s":"<b>ended ago</b>, the new one has no reading yet","c":"INFORMATIONAL","why":"Round 16 (richos-hq design/mockups/rounds/round-16/, the CEO's chosen design): \"This window ended 4 min ago — the new one has no reading yet\": what the provider's last reading says about a window that has reset; the next reading replaces it by itself."},
  {"s":"Your Mac could not save the delivery receipt. Your files are still on your phone.","c":"NOT-RENDERED","why":"An authenticated phone API delivery response. It is displayed by the phone client, not the desktop webview; retained files retry through the phone delivery path."},
  {"s":"Your Mac could not save this file just now. It is still on your phone and will be sent again.","c":"NOT-RENDERED","why":"An authenticated phone API delivery response. It is displayed by the phone client, not the desktop webview; retained files retry through the phone delivery path."},
  {"s":"Your approved reset was used. Checking the new allowance…","c":"INFORMATIONAL","why":"Reports the result of an already completed reset decision. No additional reset is implied or requested."},
  {"s":"for the quota","c":"FRAGMENT","why":"A label or interpolated piece of the quota reading, hold status or affected-limit list. It is not an independent instruction."},
  {"s":"last known usage","c":"FRAGMENT","why":"A label or interpolated piece of the quota reading, hold status or affected-limit list. It is not an independent instruction."},
  {"s":"quota MCP requires a scope, data directory and Claude executable","c":"NOT-RENDERED","why":"A diagnostic for a malformed internal reset MCP process invocation. It is written to stderr before the desktop UI starts, not returned as panel prose."},
  {"s":"unknown native push transport {transport:?}","c":"NOT-RENDERED","why":"An internal native push transport diagnostic. PhoneError translates this detail before sending a user-facing API response."},
  {"s":"waiting to continue","c":"FRAGMENT","why":"A label or interpolated piece of the quota reading, hold status or affected-limit list. It is not an independent instruction."},
  {"s":"weekly allowance including overage","c":"FRAGMENT","why":"A label or interpolated piece of the quota reading, hold status or affected-limit list. It is not an independent instruction."},
  {"s":"· can resume just after","c":"FRAGMENT","why":"A label or interpolated piece of the quota reading, hold status or affected-limit list. It is not an independent instruction."},
  {"s":"Weekly usage reached %. Agents will pause at their next step until allowance is confirmed.","c":"ACTIONABLE","control":"#quota-enabled","fixture":null,"why":"The shared automatic-pause switch is present in this weekly state. quota.js checks the weekly fixture and the switch lifecycle."},
  {"s":"Weekly usage reached %. Waiting for a confirmed reset and available allowance.","c":"ACTIONABLE","control":"#quota-release","fixture":null,"why":"The weekly hold offers the same explicit release control as a five-hour hold. quota.js checks that this control releases the weekly hold and disables automatic pause."},

  // ---- speckle.js — THE DESIGN SYSTEM'S SPECKLED GROUND (CEO, 2026-09-29) ---------------
  // `ui/speckle.js` is copied byte for byte from richos-hq design/system (speckle-app.js says
  // why), so its wording is not edited here. Every one of these is the text of an `Error`
  // thrown by `RichOSSpeckle.preset()` or `.background()` (speckle.js:336-355) to the code that
  // called it, or a piece of one: the CEO's rule, quoted into the refusal, and the two names of
  // the surfaces it forbids. The app's one caller, `speckle-app.js` `mount()`, catches any
  // throw into `RichSpeckle.state.error`, which nothing draws, and the shell carries on without
  // the canvas. `tests/speckled-ground.js` check 7 reads the refusal off the thrown error. None
  // of them reaches the DOM.
  {"s":"The splash screens on desktop and mobile apps as well as the desktop app home screen should never have that speckled background design.","c":"NOT-RENDERED","why":"speckle.js `RULE`, the CEO's rule of 2026-09-29, quoted into the Error the engine throws when asked for the splash or home surface. Thrown to the caller; speckle-app.js keeps it in RichSpeckle.state.error, which nothing renders."},
  {"s":"the splash screen (desktop or mobile)","c":"NOT-RENDERED","why":"speckle.js `NEVER.splash`, the name of a forbidden surface interpolated into the engine's thrown refusal. Never drawn."},
  {"s":"the desktop app home screen","c":"NOT-RENDERED","why":"speckle.js `NEVER.home`, the name of a forbidden surface interpolated into the engine's thrown refusal. Never drawn."},
  {"s":"RichOSSpeckle: no speckle preset exists for","c":"NOT-RENDERED","why":"The head of the Error preset() throws for a forbidden surface. A developer-facing refusal to the calling code; speckle-app.js catches it into RichSpeckle.state.error, which nothing renders."},
  {"s":"RichOSSpeckle: unknown surface \"","c":"NOT-RENDERED","why":"The head of the Error preset() throws for a surface name it does not know. Developer-facing, caught by speckle-app.js, never rendered."},
  {"s":"\"; the surfaces are \"desktop\" and \"mobile\".","c":"NOT-RENDERED","why":"The tail of the same unknown-surface Error. Developer-facing, caught by speckle-app.js, never rendered."},
  {"s":"RichOSSpeckle: unknown theme \"","c":"NOT-RENDERED","why":"The head of the Error preset() throws for a theme other than dark or light. Developer-facing, caught by speckle-app.js, never rendered."},
  {"s":"\"; the themes are \"dark\" and \"light\".","c":"NOT-RENDERED","why":"The tail of the same unknown-theme Error. Developer-facing, caught by speckle-app.js, never rendered."},
  {"s":"RichOSSpeckle.background: refused for","c":"NOT-RENDERED","why":"The head of the Error background() throws for the splash or home surface, which the CEO's rule forbids. speckled-ground.js check 7 reads it off the throw; speckle-app.js never asks for either surface, and a throw would land in RichSpeckle.state.error, which nothing renders."},
  {"s":"RichOSSpeckle.background: `surface` must be \"desktop\" or \"mobile\" (got","c":"NOT-RENDERED","why":"The head of the Error background() throws for a missing or unknown surface. speckle-app.js always passes \"desktop\"; developer-facing, never rendered."},
  {"s": "I don't have that file in this thread's output.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). An action refused because the id is no longer in the active thread's record (the thread changed under it). It states what the shell has; there is nothing to do but choose from the list the panel shows. `tests/output.js` (S6 block) drives the commands through the mock's contract. Add to chat (S7) renders it too: `output_attach` returns it through `mac_attachments.rs` and `attachments.js` shows it in `#attach-note` as '<file name>: <sentence>', as every desk refusal is."},
  {"s": "This file is a link to somewhere else, so I won't open it from here. Show in Finder still works.", "c": "ACTIONABLE", "control": "#outpanel [data-act=\"menu\"]", "fixture": null, "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Also the tooltip of every action disabled on a link or a swapped file (§6.7). The thing it says still works is in the same view: the row's and the file view's More menu (`[data-act=\"menu\"]`), whose Show in Finder stays lit. `tests/output.js` 'disabled actions on a missing file and a link' renders both. S5's viewer renders the same sentence for the preview, and Add to chat (S7) in `#attach-note` as '<file name>: <sentence>' (`output_attach` runs `output_files::check` before the desk)."},
  {"s": "This is a folder or a special file, not a regular file, so I won't open it from here. Show in Finder still works.", "c": "ACTIONABLE", "control": "#outpanel [data-act=\"menu\"]", "fixture": null, "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). The link sentence's sibling for a folder, socket or FIFO at the recorded path; the same disabled-action tooltip and the same lit Show in Finder in the More menu beside it. S5's viewer renders the same sentence for the preview (`NOT_A_FILE`), and Add to chat (S7) in `#attach-note` as '<file name>: <sentence>'."},
  {"s": "This file is no longer where it was written. If it was moved, open it from its new place; if Rich writes it again, it will be listed here.", "c": "INFORMATIONAL", "why": "Reclassified by the Output panel (S4, `output-panel.js`), which renders it in a missing file's own view (and `output_files.rs` returns it to the commands). It states where the file is not and what will happen if Rich writes it again; where he keeps his files is his, outside the app, and nothing in this view is a control for it. `tests/output.js` renders it."},
  {"s": "This source passage could not be located.", "c": "INFORMATIONAL", "why": "The Output preview reports a missing transcript passage and still opens the available file. The saved-brief source link test covers this state."},
  {"s": "I can't read this thread's output record right now.", "c": "ACTIONABLE", "control": "#op-body .op-again", "fixture": null, "why": "Reclassified by the Output panel (S4, `output-panel.js`): `list_output` refuses with it when the thread's record cannot be read, and the panel renders it with `Try again` beside it, which reads the record again; the buttons show no count meanwhile. `tests/output.js` renders it and recovers through the control."},
  {"s": "This Mac would not open it.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). `/usr/bin/open` refused Open, Open with or Show in Finder (§6.7: the shell's sentence in the notice, nothing else changes). It states the outcome and asks nothing."},
  {"s": "The apps that open this file changed since the list was shown. Choose one again.", "c": "ACTIONABLE", "control": "#op-menu .op-menu-item", "fixture": null, "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Open with... asked for an app by its place in a list the Mac no longer gives. The panel shows the list again, freshly read, at the control he used (`openWith` in output-panel.js), so the choice it asks for is on screen as it is said. `tests/output.js` 'open-menu' drives it and chooses again."},
  {"s": "That app is not one this Mac offers for this file. Choose one again.", "c": "ACTIONABLE", "control": "#op-menu .op-menu-item", "fixture": null, "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Open with... asked for a place the shown list does not have; handled as the changed-list sentence: the list is shown again at once, so the choice is on screen."},
  {"s": "Finder opens {} with {} selected.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). What Show in Finder did (§6.7). `tests/output.js` asserts it verbatim through the mock, and the S3 probe on the VM through the shell."},
  // ---- THE OUTPUT PANEL'S ACTIONS (Output side panel PRD §5.4, §6.7, slice S6; `output-panel.js`
  // "THE ACTIONS" and `output_files.rs` `output_save_copy`). `tests/output.js` renders each. -----
  {"s": "Nothing was saved.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Save a copy...: the save sheet was dismissed with Cancel (`NOTHING_SAVED`). The action says what it did; nothing to do."},
  {"s": "That is the file itself, so nothing was copied.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Save a copy...: the sheet pointed at the recorded file itself, by path or link (`SAME_FILE`); refused before a byte is written. States the outcome; Save a copy... is still in the same menu."},
  {"s": "I couldn't save the copy there: that is not a place a file can be saved.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Save a copy...: the sheet answered something with no folder or not absolute (`NOT_A_PLACE`). The system sheet never does; said rather than assumed."},
  {"s": "I couldn't save the copy.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Save a copy...: the blocking task behind the sheet stopped before it answered (`WOULD_NOT_SAVE`). States the outcome."},
  {"s": "Copied the path.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Copy path / Copy the full path: the recorded path went to the clipboard (§6.7's own sentence). `tests/output.js` asserts it and the clipboard's contents."},
  {"s": "I couldn't copy the path.", "c": "INFORMATIONAL", "why": "Rendered by the Output panel's actions (slice S6, `output-panel.js` \"THE ACTIONS\"), which call the `output_*` commands and show the shell's own sentence in the panel's notice (`#op-notice`, role=status). Copy path: the webview's clipboard refused the write. States the outcome; the same control is still beside it."},
  {"s": "Copy the full path", "c": "CONTROL", "why": "S6: the accessible name and tooltip of the copy button at the end of the file view's path line (`.of-path [data-act=\"copy\"]`, §6.4)."},
  {"s": "More actions for", "c": "FRAGMENT", "why": "S6: `More actions for <file name>`, the accessible name of a row's hover ... button (`.orow [data-act=\"menu\"]`). A CONTROL as a whole."},
  {"s": "Other ways to open", "c": "CONTROL", "why": "S6: the accessible name and tooltip of the file view's chevron beside the gold Open (`[data-act=\"open-menu\"]`, §6.4)."},
  {"s": "Save a copy…", "c": "CONTROL", "why": "S6: the menu item (rows, the file view's ... and its chevron) that shows the system save sheet through `output_save_copy`."},
  {"s": "Show in Finder", "c": "CONTROL", "why": "S6: the menu item that calls `output_reveal`."},
  // Monthly API credits in Claude accounts.
  {"s": "Its week is used up. Rich comes back to it once it is fresh again.", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "Rich comes back to it once it is fresh again.", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "<p class=\"acc-note\">Rich and the team are working on API credits.</p>", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "<p class=\"cr-sub\">Included with Claude plan every month: $200 on Ultra, $100 on Max.</p>", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "<div class=\"acc-banner\" role=\"status\"><span class=\"acc-banner-icon\"></span><div class=\"acc-banner-main\"> <p class=\"acc-banner-head\">Rich and the team are working on API credits</p> <p class=\"acc-banner-body\">, so at they carried on with monthly API credits. Nothing stopped. They go back to when it is fresh again .</p></div></div>", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "Using API credits", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "On API credits again at", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "Using , back from API credits", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "Back on your plan at", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "<div class=\"acc-handover\" aria-hidden=\"true\"><span>Then API credits, when is used up</span></div>", "c": "INFORMATIONAL", "why": "The account sheet reports which source Rich uses and when it changes automatically."},
  {"s": "Anthropic did not accept this key. Check that you copied all of it, from the organization linked on claude.ai, then try again.", "c": "ACTIONABLE", "why": "The password field accepts a new attempt without redisplaying the rejected key.", "control": "#cr-key-input", "fixture": null},
  {"s": "Paste the key first. It is the long line the Console shows once, right after you create it.", "c": "ACTIONABLE", "why": "The password field accepts a new attempt without redisplaying the rejected key.", "control": "#cr-key-input", "fixture": null},
  {"s": "RichOS could not reach Anthropic to check the key. Try again.", "c": "ACTIONABLE", "why": "The password field accepts a new attempt without redisplaying the rejected key.", "control": "#cr-key-input", "fixture": null},
  {"s": "the key could not be read from Keychain", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "Anthropic turned the key down", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "this month's credits are used up", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "Anthropic asked RichOS to slow down", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "week is used up", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "reached its limit for switching", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "API credits stopped: .", "c": "FRAGMENT", "why": "Part of the reason for a transition in the recent changes list or banner."},
  {"s": "The team is paused: RichOS couldn't read the key", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "week is used up and the key for API credits could not be read from your Mac's Keychain. The team waits until is fresh again . Nothing is lost.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "To keep going now, connect the key again.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "The team is paused: Anthropic turned the key down", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "The key may have been deleted or turned off in the Claude Console. The team waits until is fresh again . Nothing is lost.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "To keep going now, replace the key.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "The key could not be read from Keychain.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "Anthropic turned the key down.", "c": "ACTIONABLE", "why": "The stopped key can be replaced from its plan row or the banner.", "control": ".acc-banner [data-act=replace], .cr-card [data-act=replace], #cr-key-input", "fixture": null},
  {"s": "Connect the key again", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "Replace the key", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "See the balance in the Console", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "'s API credits", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "Keep working on API credits when the plan runs out", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "<button class=\"acc-btn\" type=\"button\" data-act=\"replace\" data-plan=\"\">Replace key</button><button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-act=\"key-remove\" data-plan=\"\">Remove key</button>", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "<div class=\"acc-how-sec\"><p class=\"acc-how-h\" id=\"cr-hold-h\">Before is used up</p> <div class=\"acc-choice\" role=\"radiogroup\" aria-labelledby=\"cr-hold-h\"> <button class=\"acc-opt\" type=\"button\" role=\"radio\" id=\"cr-hold-credits\" data-act=\"hold\" data-v=\"credits\" aria-checked=\"\"><span class=\"acc-radio\"></span><span><span class=\"acc-opt-t\">Keep going on API credits</span><span class=\"acc-opt-s\">The default. When Rich would pause the team near the limit, the team moves to API credits instead.</span></span></button> <button class=\"acc-opt\" type=\"button\" role=\"radio\" id=\"cr-hold-pause\" data-act=\"hold\" data-v=\"pause\" aria-checked=\"\"><span class=\"acc-radio\"></span><span><span class=\"acc-opt-t\">Pause the team first</span><span class=\"acc-opt-s\">As without credits: the team pauses near the limit. API credits take over only once Claude says the plan is used up, so they last longer.</span></span></button> </div></div>", "c": "CONTROL", "why": "Labels and controls for connecting a plan, choosing when to switch and managing its key."},
  {"s": "The team is paused: this month's API credits are used up", "c": "ACTIONABLE", "why": "The balance button opens the linked organization’s billing page.", "control": "[data-link=balance]", "fixture": null},
  {"s": "The linked organization has no credits left and RichOS never buys any. The team waits until is fresh again . Nothing is lost.", "c": "ACTIONABLE", "why": "The balance button opens the linked organization’s billing page.", "control": "[data-link=balance]", "fixture": null},
  {"s": "New credits arrive after your next plan payment.", "c": "ACTIONABLE", "why": "The balance button opens the linked organization’s billing page.", "control": "[data-link=balance]", "fixture": null},
  {"s": "This month's credits are used up.", "c": "ACTIONABLE", "why": "The balance button opens the linked organization’s billing page.", "control": "[data-link=balance]", "fixture": null},
  {"s": "<div class=\"cr-spend\"><span>About <b></b> used since , as Claude Code counts it.</span><button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-act=\"link\" data-link=\"balance\">See the balance in the Console</button></div>", "c": "ACTIONABLE", "why": "The balance button opens the linked organization’s billing page.", "control": "[data-link=balance]", "fixture": null},
  {"s": "Waiting a moment: Anthropic asked RichOS to slow down", "c": "INFORMATIONAL", "why": "The provider check or retry is automatic and requires no input."},
  {"s": "Too many requests went out on this key at once. Rich tries API credits again at by himself and until then the team waits. Nothing is lost.", "c": "INFORMATIONAL", "why": "The provider check or retry is automatic and requires no input."},
  {"s": "<p class=\"cr-plan-s\">Checking the key with Anthropic…</p>", "c": "INFORMATIONAL", "why": "The provider check or retry is automatic and requires no input."},
  {"s": "Anthropic asked RichOS to slow down. Trying again at .", "c": "INFORMATIONAL", "why": "The provider check or retry is automatic and requires no input."},
  {"s": "<div class=\"cr-setup\" id=\"cr-setup\"><div class=\"acc-add-top\"><h3 class=\"acc-add-title\"></h3></div> <div class=\"acc-waiting\" role=\"status\"><span class=\"acc-ring\" aria-hidden=\"true\"></span><p>Checking the key with Anthropic…</p></div></div>", "c": "INFORMATIONAL", "why": "The provider check or retry is automatic and requires no input."},
  {"s": "<p class=\"cr-plan-s\">Not connected yet. Follow the three steps below.</p>", "c": "ACTIONABLE", "why": "Setup provides direct billing and Console buttons and the secure input for the key.", "control": "#cr-key-input", "fixture": null},
  {"s": "<div class=\"cr-warn\" role=\"note\"><div><p class=\"cr-warn-h\">A key can spend everything in its organization</p> <p class=\"cr-warn-p\">The included monthly credits go first, then any credits bought there and auto-reload can buy more. To spend only the included credits, link an organization of its own, with no credits bought and auto-reload off. Pick it with care: changing the link later takes Anthropic support.</p></div></div>", "c": "ACTIONABLE", "why": "Setup provides direct billing and Console buttons and the secure input for the key.", "control": "#cr-key-input", "fixture": null},
  {"s": "<li><span class=\"cr-num\" aria-hidden=\"true\"></span><div><p class=\"cr-step-t\">Paste the key here</p> <div class=\"cr-key\"><label class=\"sr-only\" for=\"cr-key-input\">API key</label><input id=\"cr-key-input\" type=\"password\" autocomplete=\"off\" spellcheck=\"false\" placeholder=\"Paste the key you just copied\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"cr-connect\" data-act=\"connect\" data-plan=\"\">Connect</button></div> <p class=\"cr-safe\"><span>It goes straight into your Mac's Keychain. RichOS never shows it again and never puts it in a conversation or a log.</span></p></div></li>", "c": "ACTIONABLE", "why": "Setup provides direct billing and Console buttons and the secure input for the key.", "control": "#cr-key-input", "fixture": null},
  {"s": "<li><span class=\"cr-num\" aria-hidden=\"true\"></span><div><p class=\"cr-step-t\">Create a key in that organization</p> <p class=\"cr-step-s\">In the Claude Console, choose organization at the top and open <b>API keys</b>. Click <b>Create key</b>, pick <b>Somewhere else</b>, name the key RichOS and set <b>Expires</b> to <b>Never</b> so you never have to replace it. Copy&nbsp;it.</p> <div class=\"cr-step-a\"><button class=\"acc-btn\" type=\"button\" data-act=\"link\" data-link=\"keys\">Open the Claude Console</button></div></div></li>", "c": "ACTIONABLE", "why": "Setup provides direct billing and Console buttons and the secure input for the key.", "control": "#cr-key-input", "fixture": null},
  {"s": "<ol class=\"cr-steps\"><li><span class=\"cr-num\" aria-hidden=\"true\">1</span><div><p class=\"cr-step-t\">Link a Console organization to plan</p> <p class=\"cr-step-s\">On claude.ai, signed in as this Claude account: <b>Settings &gt; Billing &gt; API credits &gt; Link organization</b>. Already linked? Go on to step 2.</p> <div class=\"cr-step-a\"><button class=\"acc-btn\" type=\"button\" data-act=\"link\" data-link=\"billing\">Open claude.ai billing</button></div></div></li></ol>", "c": "ACTIONABLE", "why": "Setup provides direct billing and Console buttons and the secure input for the key.", "control": "#cr-key-input", "fixture": null},
  {"s": "<p class=\"cr-plan-s\"><span>Key connected . In use now.</span></p>", "c": "ACTIONABLE", "why": "The plan row includes controls to disable, replace or remove the stored key.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<p class=\"cr-plan-s\"><span>Key connected , kept in your Mac's Keychain.</span></p>", "c": "ACTIONABLE", "why": "The plan row includes controls to disable, replace or remove the stored key.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<p class=\"cr-plan-s\"><span>Off. The key stays in your Keychain until you remove it.</span></p>", "c": "ACTIONABLE", "why": "The plan row includes controls to disable, replace or remove the stored key.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<p class=\"cr-caution\"><span>A key spends from its whole organization, including any credits bought there. Keep auto-reload off there to spend only the included credits.</span></p>", "c": "ACTIONABLE", "why": "The plan row includes controls to disable, replace or remove the stored key.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<p class=\"cr-plan-s\">Off. 's plan comes with its own monthly credits.</p>", "c": "ACTIONABLE", "why": "Each plan has a switch for starting setup.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<p class=\"cr-plan-s\">Off. When your plan is used up, the team pauses until it is fresh again.</p>", "c": "ACTIONABLE", "why": "Each plan has a switch for starting setup.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "Each Claude plan comes with its own monthly API credits: $200 on Ultra, $100 on Max. Turn on the plans you want Rich to use when every plan is used up.", "c": "ACTIONABLE", "why": "Each plan has a switch for starting setup.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "Your Claude plan comes with monthly API credits: $200 on Ultra, $100 on Max. Turned on, Rich and the team carry on with them when your plan is used up instead of pausing, then go back to the plan once it is fresh again.", "c": "ACTIONABLE", "why": "Each plan has a switch for starting setup.", "control": ".cr-card [data-act=toggle]", "fixture": null},
  {"s": "<div class=\"acc-confirm\"><span>Remove the key for API credits? RichOS deletes it from this Mac's Keychain and turns API credits off. When is used up, the team pauses until it is fresh again.</span> <button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"cr-remove-yes\" data-act=\"key-remove-yes\" data-plan=\"\">Remove the key</button><button class=\"acc-btn\" type=\"button\" data-act=\"key-remove-no\" data-plan=\"\">Keep it</button></div>", "c": "ACTIONABLE", "why": "The confirmation includes both remove and keep controls.", "control": "#cr-remove-yes", "fixture": null},
  {"s": "<div class=\"acc-banner\" role=\"status\"><span class=\"acc-banner-icon\"></span><div class=\"acc-banner-main\"> <p class=\"acc-banner-head\">Back on at </p> <p class=\"acc-banner-body\"> was fresh again, so Rich and the team moved off API credits by themselves. About of API credits went to the work while was used up.</p> <div class=\"acc-banner-acts\"><button class=\"acc-btn\" type=\"button\" data-act=\"credit-ok\">Got it</button></div></div></div>", "c": "ACTIONABLE", "why": "Got it dismisses the return to plan notice.", "control": "[data-act=credit-ok]", "fixture": null},
  {"s": "You turned on API credits.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "You turned off API credits.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "You replaced the key for API credits.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "You removed the key for API credits.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "Rich and the team moved to <b>API credits</b>. week was used up.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "Back on <b></b>. Its week was fresh again.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "The new key works. Rich and the team are back to work on API credits.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "The new key works and the old one is gone from this Mac.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "<b>API credits are ready.</b> Rich uses them when is used up.", "c": "INFORMATIONAL", "why": "The result of a completed change in Claude account settings."},
  {"s": "Team paused: API credits stopped", "c": "ACTIONABLE", "why": "The Claude accounts row opens the sheet with the stop reason and recovery options.", "control": "#set-accounts-open", "fixture": null},
  {"s": "The key is removed from this Mac and API credits are off. The key still works in the Claude Console: delete it there if you no longer use it.", "c": "ACTIONABLE", "why": "After local removal the Console button opens key management.", "control": "[data-link=keys]", "fixture": null},
  {"s": "RichOS could not update the key in Keychain. Try again.", "c": "ACTIONABLE", "why": "The connection form or the plan row remains available for another attempt.", "control": "#cr-key-input, .cr-card [data-act=toggle]", "fixture": null},
  {"s": "<h3 class=\"acc-how-title\">When your account fills up</h3> <p class=\"acc-how-p\"></p> <p class=\"acc-how-p is-soft\">Your own conversation with Rich never pauses.</p> <div class=\"acc-promo\"><p class=\"acc-how-h\">Keep the team going with a second account</p> <p class=\"acc-how-p\">If you have more than one Claude account, add them all. Rich uses one at a time and switches to the next when it is nearly full, so the team does not have to wait.</p> </div>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the right column with one account: what happens when it fills up, and the offer of a second with its own button. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<h3 class=\"acc-how-title\">How Rich uses your accounts</h3> <p class=\"acc-how-p\">Rich uses one account at a time. When its weekly limit is almost used up, he <b>switches to the next one by himself</b>. Nothing stops and nothing is lost.</p> <p class=\"acc-how-p is-soft\">Next is always the account whose week is fresh again soonest, so none of your weekly limit goes to waste. To use a different account first, press Use this one now on it.</p>", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. accounts.js: the right column with two or more accounts and none with a five-hour window, so no 5-hour choice is drawn; how Rich uses them and Recent changes, nothing to act on. tests/accounts.js renders it (no five-hour window check) with contrast computed."},
  // ---- CLAUDE ACCOUNTS FOR EVERYONE (round 18, the CEO's feedback item 9 of 2026-10-06; `accounts.js`). -----
  {"s": "Can't move yet: work is still running on", "c": "INFORMATIONAL", "why": "Rich, 2026-10-29 (the CEO: \"I saw \\\"switching to home\\\" and the Home account was listed first in the list. But apparently it didn't actually switch.\"): a decided switch whose move has not happened because work still runs on the account being left (work_host.rs Renewal::Waits, claude_accounts.rs Accounts::move_waits). It says so in plain words; the move happens by itself when that work finishes, and Use this one now is on the cards. tests/accounts.js renders it in both themes with contrast computed. This is the Settings row's line."},
  {"s": "Can't move yet: work is still running on .", "c": "INFORMATIONAL", "why": "Rich, 2026-10-29 (the CEO: \"I saw \\\"switching to home\\\" and the Home account was listed first in the list. But apparently it didn't actually switch.\"): a decided switch whose move has not happened because work still runs on the account being left (work_host.rs Renewal::Waits, claude_accounts.rs Accounts::move_waits). It says so in plain words; the move happens by itself when that work finishes, and Use this one now is on the cards. tests/accounts.js renders it in both themes with contrast computed. This opens the note on the card of the account still in use."},
  {"s": "% of this week used", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the Settings row's line with one account from 85% of the week: \"86% of this week used\", in gold. INFORMATIONAL as a whole: the row itself opens the sheet. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<b></b> is ready. Rich switches to it when is nearly full.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the sheet's line once an added account's sign-in comes back as a different account (\"Work is ready. Rich switches to it when Home is nearly full.\"). States what happened and what Rich will do. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<b></b> is signed in.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): an added account's Sign in finished. States the outcome. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<b>Used up for this week.</b>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card's weekly meter at 99% or more, followed by when it is fresh again. Rich switches by himself; nothing to do. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<button class=\"acc-btn\" type=\"button\" data-act=\"use\" data-id=\"\" aria-label=\"Use now\">Use this one now</button>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Use this one now on a card with room (feedback item 8, drawn in round 18). tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<button class=\"acc-slot\" type=\"button\" data-act=\"add-open\"><span class=\"acc-slot-plus\"></span><span><span class=\"acc-slot-title\">Add another Claude account</span><span class=\"acc-slot-body\">Have a second Claude account, for example one for work? Add it here and Rich switches to it when this one is nearly full.</span></span></button>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the empty place a second card would go, with one account: the button that starts adding one. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-add\" id=\"acc-add\"> <p class=\"acc-add-body\">Give a name only you see, so you can tell them apart.</p> <div class=\"acc-fields\"> <label class=\"acc-field\">The new account<input id=\"acc-nu\" type=\"text\" maxlength=\"24\" placeholder=\"For example: Work\" value=\"\" autocomplete=\"off\"></label></div> <div class=\"acc-add-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"acc-continue\" data-act=\"add-next\">Continue</button><button class=\"acc-btn\" type=\"button\" data-act=\"add-cancel\">Cancel</button></div></div>", "c": "ACTIONABLE", "control": "#acc-nu, #acc-continue", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): adding, step 1 of 2: the names, with the fields and Continue beside them. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-add\" id=\"acc-add\"> <p class=\"acc-add-body\">Sign in with your <b></b> account in the browser window that just opened, then come back here.</p> <div class=\"acc-waiting\" role=\"status\"><span class=\"acc-ring\" aria-hidden=\"true\"></span><p>Waiting for you to finish signing in…</p></div> <div class=\"acc-add-acts\"><button class=\"acc-btn\" type=\"button\" data-act=\"add-again\">Open the sign-in page again</button><button class=\"acc-btn\" type=\"button\" data-act=\"add-cancel\">Cancel</button></div></div>", "c": "ACTIONABLE", "control": "#acc-add [data-act=\"add-again\"]", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): adding, step 2 of 2, while Claude's sign-in page is open in the browser: Open the sign-in page again and Cancel are beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-add\" id=\"acc-add\"> <p class=\"acc-add-body\">You signed in as <b></b> again. To add , sign in with your other Claude account.</p> <p class=\"acc-add-body is-soft\">In your browser, sign out of Claude first, then press Try again.</p> <div class=\"acc-add-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"acc-try-again\" data-act=\"add-again\">Try again</button><button class=\"acc-btn\" type=\"button\" data-act=\"add-cancel\">Cancel</button></div></div>", "c": "ACTIONABLE", "control": "#acc-try-again", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the same Claude account signed in again (main.rs claude_account_sign_in_poll, provider_auth::same_account): Try again is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-add\" id=\"acc-add\"> <p class=\"acc-add-body\">Your browser opens Claude's own sign-in page. Sign in with your <b></b> account, not the one you already use, then come back here.</p> <p class=\"acc-add-body is-soft\">RichOS never sees your password.</p> <div class=\"acc-add-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"acc-open-signin\" data-act=\"add-go\">Open sign-in</button><button class=\"acc-btn\" type=\"button\" data-act=\"\"></button></div></div>", "c": "ACTIONABLE", "control": "#acc-open-signin", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): adding, step 2 of 2: Open sign-in is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-banner\" role=\"status\"><span class=\"acc-banner-icon\"></span><div class=\"acc-banner-main\"> <p class=\"acc-banner-head\"></p><p class=\"acc-banner-body\">.</p> <div class=\"acc-banner-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" data-act=\"add-open\">Add another account</button></div></div></div>", "c": "ACTIONABLE", "control": ".acc-banner [data-act=\"add-open\"]", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): every account close to its weekly limit: the banner says what happens when they run out, with Add another account beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-banner\" role=\"status\"><span class=\"acc-banner-icon\"></span><div class=\"acc-banner-main\"> <p class=\"acc-banner-head\">Rich switched to at </p> <p class=\"acc-banner-body\"></p> <div class=\"acc-banner-acts\"><button class=\"acc-btn\" type=\"button\" data-act=\"banner-ok\" data-at=\"\">Got it</button></div></div></div>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): why it switched, the sheet's banner: when and why, with Got it to put it away. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-confirm\"><span>Remove <b></b> from RichOS? RichOS signs out of it here. Nothing changes on the account itself and you can add it back any time.</span> <button class=\"acc-btn acc-btn-primary\" type=\"button\" id=\"acc-remove-yes\" data-act=\"remove-yes\" data-id=\"\">Remove </button><button class=\"acc-btn\" type=\"button\" id=\"acc-remove-no\" data-act=\"remove-no\">Keep it</button></div>", "c": "ACTIONABLE", "control": "#acc-remove-yes, #acc-remove-no", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Remove's one question, with Remove <name> and Keep it beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-meter\" data-k=\"\"><span class=\"acc-meter-label\"></span><span class=\"acc-meter-bar\" role=\"img\" aria-label=\": not reported yet\"><b style=\"width:0\"></b></span> <span class=\"acc-meter-num\"></span><span class=\"acc-meter-when\">Not reported yet</span></div>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card's meter for a window the reading does not carry: Not reported yet. Nothing guessed. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-more\"><button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-act=\"add-open\">Add another account</button></div>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Add another account under the cards, with two or more. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-note-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" data-note-act=\"add\">Add a second account</button><button class=\"acc-btn\" type=\"button\" data-note-act=\"not-now\">Not now</button></div>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the buttons under Rich's one-time suggestion of a second account (quota.rs note_accounts): Add a second account and Not now. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-note-acts\"><button class=\"acc-btn acc-btn-primary\" type=\"button\" data-note-act=\"add\">Add another account</button><button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-note-act=\"see\">See your accounts</button></div>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the buttons under Rich's line that every account is close to its week: Add another account and See your accounts. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"acc-note-acts\"><button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-note-act=\"see\">See your accounts</button></div>", "c": "CONTROL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the button under Rich's switch line (claude_accounts.rs switch_to): See your accounts. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<p class=\"acc-after\"> is added. I will switch to it when is nearly full.</p>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): under Rich's suggestion once a second account is added: what he will do. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<p class=\"acc-after\">Okay. You can add one any time in Settings, under Claude accounts.</p>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Rich's answer to Not now: where the feature lives. Nothing is asked. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<section class=\"overlay-panel acc-panel\"> <header class=\"acc-heading\"><div><p class=\"acc-eyebrow\">Settings</p><h2 id=\"acc-title\">Claude accounts</h2><p id=\"acc-lede\" class=\"acc-lede\"></p></div> <button id=\"acc-close\" type=\"button\" aria-label=\"Close Claude accounts\"><svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" aria-hidden=\"true\"><path d=\"M6 6l12 12M18 6L6 18\"/></svg></button></header> <div class=\"acc-body\"><div id=\"acc-col\" class=\"acc-col\"></div><div id=\"acc-how\" class=\"acc-how\"></div></div> <p id=\"acc-who-status\" class=\"sr-only\" role=\"status\"></p></section>", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the sheet's scaffold: Settings, Claude accounts, and Close. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"acc-pill is-resting\"><i></i>Not signed in</span>", "c": "ACTIONABLE", "control": "#accounts-sheet [data-act=\"sign\"], #accounts-sheet [data-act=\"sign-one\"]", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card for an account with no reading: Sign in is on the card. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "All accounts are close to their weekly limit", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): \"All 3 accounts are close to their weekly limit\", the banner's head with three or more. INFORMATIONAL as a whole; the banner carries Add another account. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Almost used up.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card's weekly meter from 90% to 99%, in gold, followed by when it is fresh again. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Both accounts are close to their weekly limit", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the banner's head with two accounts both at 90% or more of the week; the banner carries Add another account. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Finish signing in in your browser, then come back here.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card's line while its Sign in runs in the browser Claude's sign-in page opened; it says where the step is and that the card comes back by itself. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Give the new account a name, for example Work.", "c": "ACTIONABLE", "control": "#acc-nu", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): step 1's check: the field it asks for is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "It is fresh again .", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): \"It is fresh again Thu 9:00 AM.\" inside the banner's why. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Its week is fresh again soonest, so it goes next.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the Next card's line: why it is next (plan answer 1). tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "This account is not signed in on this Mac, so Rich cannot answer you yet. Sign in here.", "c": "ACTIONABLE", "control": "#accounts-sheet [data-act=\"sign-one\"]", "fixture": "accounts-signed-out", "why": "A new user's first run (2026-10-21): the card said \"In use now\" and \"No reading yet\" on a Mac where nobody had signed in. quota.rs `View::signed_in` carries Claude Code's own `auth status` verdict; `accounts.js` draws it. docs/development/failure-classes/unknown-state-shown-as-pending.md. The card in use, signed out: Sign in on the card opens the app's own sign-in."},
  {"s": "Not signed in on this Mac", "c": "ACTIONABLE", "control": "#set-accounts-open", "fixture": "accounts-row-signed-out", "why": "A new user's first run (2026-10-21): the card said \"In use now\" and \"No reading yet\" on a Mac where nobody had signed in. quota.rs `View::signed_in` carries Claude Code's own `auth status` verdict; `accounts.js` draws it. docs/development/failure-classes/unknown-state-shown-as-pending.md. The Settings row's line, in gold: the row opens the sheet whose card has Sign in."},
  {"s": "Checking whether this account is signed in on this Mac.", "c": "INFORMATIONAL", "fixture": "accounts-checking", "why": "A new user's first run (2026-10-21): the card said \"In use now\" and \"No reading yet\" on a Mac where nobody had signed in. quota.rs `View::signed_in` carries Claude Code's own `auth status` verdict; `accounts.js` draws it. docs/development/failure-classes/unknown-state-shown-as-pending.md. The card in use before the first check has answered; nothing to do, and it is replaced by the verdict when the check returns."},
  {"s": "Not used in the last 5 hours", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a card's 5-hour meter at 0%. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich and the team are working on this one.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the In use now card's line with two or more accounts (with the agents counted when any are). tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich and the team work on one Claude account at a time. When it is nearly full, Rich switches to the next one by himself, so the work keeps going.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the sheet's lede with two or more. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich and the team work on this account.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the one account's card line. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"acc-pill is-inuse\"><i></i>Still in use</span>", "c": "INFORMATIONAL", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): the pill on the account being left while work still runs on it; a status, and the Use this one now control stays on the other cards."},
  {"s": "<span class=\"acc-pill is-next\"><i></i>Switching to this one</span>", "c": "INFORMATIONAL", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): the pill on the account being moved to; a status that resolves by itself when the work finishes, nothing to press."},
  {"s": "Rich moves here with his next reply.", "c": "INFORMATIONAL", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): the in-use card's note: Rich is still on another account and moves here on his own. Nothing for the CEO to do."},
  {"s": "Rich moves to with his next reply.", "c": "FRAGMENT", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): `Rich moves to ${to} with his next reply.`; the account label is filled in at run time."},
  {"s": "The team is finishing the step it is on here, then moves to .", "c": "FRAGMENT", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): `The team is finishing the step it is on here, then moves to ${to}.`; the account label is filled in at run time."},
  {"s": "The team moves here once it finishes the step it is on.", "c": "INFORMATIONAL", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): the in-use card's note while the team is still on another account; it moves by itself, nothing to press."},
  {"s": "working on this one now.", "c": "FRAGMENT", "why": "Account-switch fix (CEO 2026-10-19, v1.2.1, `accounts.js` movingNote and the leaving/arriving pills): tail of the subject plus working on this one now; the subject (Rich is, The team is, Rich and the team are) is chosen at run time."},
  {"s": "Rich can use it again once its week is fresh.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a Resting card's line: its week is used up and Rich switches back by himself. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich now uses <b></b>.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the confirmation after Use this one now, with Undo beside it, and which account is next or when Rich switches again. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Can't move yet: work is still running on <b></b>.", "c": "INFORMATIONAL", "why": "Review rv-20261029T150133Z-2f57a3fd-6d74, finding 2 (`accounts.js` moveSaid; item 3 of the CEO's 2026-10-29: \"It never shows a switch that didn't happen\"): the line after Use this one now while the decided move is blocked because work still runs on the account being left. It says what happened; the move happens by itself when that work finishes, and Undo is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Switching to <b></b>.", "c": "INFORMATIONAL", "why": "Review rv-20261029T150133Z-2f57a3fd-6d74, finding 2 (`accounts.js` moveSaid): the line after Use this one now while the decided move is under way; it becomes \"Rich now uses ...\" once the work runs on that account. Nothing to press; Undo is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich still uses <b></b>.", "c": "INFORMATIONAL", "why": "Review rv-20261029T150133Z-2f57a3fd-6d74, finding 2 (`accounts.js` moveSaid): the line after Use this one now when the account chosen is no longer the one being moved to and the work has not moved, so it says which account is really in use instead of claiming a switch. Undo is beside it and Use this one now stays on the cards."},
  {"s": "Rich switched to . reached % of its .", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): why it switched, Recent changes: the automatic switch and its reason (claude_accounts.rs Change). tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich switched to . reached a Claude usage limit.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Recent changes for a switch after a usage-limit refusal. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Sign in to this account and Rich can use it.", "c": "ACTIONABLE", "control": "#accounts-sheet [data-act=\"sign\"]", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): an added account with no reading: Sign in is on the card. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "That is the account you already use as <b></b>. Sign in with your other Claude account.", "c": "ACTIONABLE", "control": "#accounts-sheet [data-act=\"sign\"]", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): an added account's Sign in came back as an account already in use; the card's Sign in is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "That name is taken. Pick a different one.", "c": "ACTIONABLE", "control": "#acc-nu", "fixture": null, "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): step 1's check: the field is beside it. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Using , switched", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): \"Using Work, switched 11:01 AM\", the Settings row's line for six hours after a switch. INFORMATIONAL as a whole. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "This account is signed in on this Mac. Claude Code does not report usage limits for it, so there are none to show.", "c": "INFORMATIONAL", "why": "quota.rs `ReadError::SignedInNoLimits` (Claude Code reported no limits and its own `auth status` says this account is signed in), drawn by `accounts.js` on a card with no reading whose `signedIn` is true, in use or not, and by `quota.js` on such an account's lane in Technical view (reviews rv-20261021T213648Z-b3f0990a-85f9, rv-20261021T234558Z-10df0b1f-03b0 finding 2 and rv-20261022T014956Z-56662dcd-dcc3 finding 1). Nothing to do: the account is signed in and has no limits to show. tests/accounts.js renders it in use and not in use, and measures the card not in use in both themes with contrast computed; tests/quota.js renders the lane."},
  {"s": "Waiting its turn.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): a Ready card's line. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "When run out, the team pauses until is fresh again . Nothing is lost.", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the both-near banner's second sentence. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Why: had used % of its . Nothing stopped and the team carried on.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): why it switched, the banner's body for a weekly or 5-hour switch. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Why: reached a Claude usage limit, so the step it was on ran again on .", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the banner's body after a usage-limit refusal. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "You removed .", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): Recent changes: an account he removed. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Your Claude account", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the one account's card name until it is named. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "is removed from RichOS. You can add it back any time.", "c": "INFORMATIONAL", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): the line after Remove. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "the new account", "c": "FRAGMENT", "why": "Round 18 (richos-hq design/mockups/rounds/round-18/, the CEO's feedback item 9 of 2026-10-06, `accounts.js`): step 2's title and body before a name is typed. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"acc-who-label\">Signed in as</span><span class=\"acc-who-addr\"></span>", "c": "INFORMATIONAL", "why": "Round 31, item 18 (richos-hq design/mockups/rounds/round-31/item-18-which-account.html; the CEO 2026-10-18, built on his yes of 2026-10-19), `accounts.js`: an account card's line after Show email: the email that account's own Claude Code sign-in names, for 8 seconds beside the ring and Hide. It states who the account is and asks nothing. tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Claude Code did not say which email uses.", "c": "FRAGMENT", "why": "Round 31, item 18 (richos-hq design/mockups/rounds/round-31/item-18-which-account.html; the CEO 2026-10-18, built on his yes of 2026-10-19), `accounts.js`: the screen-reader announcement composed with the account's name, said only into `#acc-who-status` (sr-only) after Show email when the answer names no address: `Claude Code did not say which email <name> uses.` The visible line is the card's own sentence. It states a fact and asks nothing."},
  {"s": "That account is no longer on this Mac.", "c": "NOT-RENDERED", "why": "Round 31, item 18 (richos-hq design/mockups/rounds/round-31/item-18-which-account.html; the CEO 2026-10-18, built on his yes of 2026-10-19), `accounts.js`: main.rs `claude_account_email` refusing an id no account has. accounts.js never shows this text: a refused read is drawn as the card's could-not-read line, so this never reaches the DOM."},
  {"s": "is not signed in on this Mac.", "c": "FRAGMENT", "why": "Round 31, item 18 (richos-hq design/mockups/rounds/round-31/item-18-which-account.html; the CEO 2026-10-18, built on his yes of 2026-10-19), `accounts.js`: the tail of the screen-reader announcement `<name> is not signed in on this Mac.` in `#acc-who-status` after Show email on a signed-out account. It states a fact; the card beside it carries Sign in where one applies."},
  {"s": "is signed in as . It hides again in seconds.", "c": "FRAGMENT", "why": "Round 31, item 18 (richos-hq design/mockups/rounds/round-31/item-18-which-account.html; the CEO 2026-10-18, built on his yes of 2026-10-19), `accounts.js`: the screen-reader announcement `<name> is signed in as <email>. It hides again in 8 seconds.` in `#acc-who-status` after Show email. It states who the account is and asks nothing."},
  {"s": "{} RichOS will try again in {when}, in the same conversation, so nothing is lost. This is retry {} of {MAX_OVERLOAD_RETRIES}.", "c": "ACTIONABLE", "control": "#stop", "fixture": null, "why": "`UpstreamFault::Overloaded` while RichOS waits to retry on its own schedule (1, 2, 5, 10, 20, 40, 80 minutes). The wait is his to end: Stop ends it and nothing is sent again (core test `his_stop_during_the_wait_ends_it_and_nothing_is_sent_again`); #stop is on screen while the conversation is working."},

  // Dictation slice 1: the tool's and its launcher's operator lines. None reaches the DOM.
  {"s": "--parent needs a process id", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `tool::parse` refusal, printed by `tool::main` with `eprintln!(\"[richos-dictation] {why}\")` (tool.rs:117) and exit 2. Its reader is whoever started the tool: the app passes both arguments itself (dictation_app.rs)."},
  {"s": "unknown argument {other}", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `tool::parse` refusal, printed by `tool::main` with `eprintln!` (tool.rs:117) and exit 2; the app always passes exactly `--data-dir` and `--parent`."},
  {"s": "--data-dir needs a folder", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command, so nothing it says reaches this webview. `tool::parse` refusal (tool.rs:162) of a `--data-dir` with no folder after it, printed by `tool::main` with `eprintln!` and exit 2; the app passes its own absolute data folder, and a launchd start (slice 5) passes none and computes the installed one."},
  {"s": "--data-dir must be absolute", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `tool::parse` refusal, printed by `tool::main` with `eprintln!` (tool.rs:117) and exit 2; the app passes its own absolute data folder."},
  {"s": "the dictation key could not be claimed: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `ipc::claim` failed; `tool::main` writes this to dictation.log (`log::line`, tool.rs:143) and exits 2."},
  {"s": "the dictation tool could not start its event loop: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. The tool's own window-less Tauri builder failed; written to dictation.log (`log::line`, tool.rs:220), exit 2."},
  {"s": "dictation: model {id}, {secs:.2} s of audio, decoded in {latency} ms: nothing meaningful, {}", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. A dictation.log line (`log::line`, tool.rs:450): the transcript was judged empty. It never carries the words."},
  {"s": "a dictation's scratch folder could not be removed: {error}", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `Scratch`'s drop (scratch.rs:42) writes this to dictation.log with `log::line`."},
  {"s": "a dictation's scratch folder carries no owner record: {error}", "c": "NOT-RENDERED", "why": "The dictation tool (`--richos-dictation`, dictation/tool.rs) is a separate process with no window of this webview's. `Scratch::new` (scratch.rs) writes this to dictation.log with `log::line` when the folder's owner record cannot be written; the dictation goes on, and the app's sweep takes the folder after the age floor."},
  {"s": "macOS refused the key tap (Accessibility is not allowed)", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `KeyTap::start`'s Err (keytap.rs:198); `Tool::ensure_tap` writes it to dictation.log (`log::line`, tool.rs:289)."},
  {"s": "could not identify the exiting RichOS process", "c": "NOT-RENDERED", "why": "The RichScribe update-exit marker reports this process identity error to stderr only."},
  {"s": "the key tap thread ended before it started", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `KeyTap::start`'s Err (keytap.rs:224); `Tool::ensure_tap` writes it to dictation.log (`log::line`, tool.rs:289)."},
  {"s": "no general pasteboard", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `insert::insert` / `insert::copy_only` Err (insert.rs:451, :482); `tool::write` writes it to dictation.log (`log::line`, tool.rs:456 and :460) and returns a `Problem` tag."},
  {"s": "the words could not be written to the clipboard", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `insert::insert` / `insert::copy_only` Err (insert.rs:457, :461, :483); `tool::write` writes it to dictation.log (`log::line`, tool.rs:456 and :460) and returns a `Problem` tag."},
  {"s": "{} is {why}; refusing to use it", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. `ipc::prepare_dir` refusal of the runtime folder (ipc.rs:68), reached only through `ipc::claim`, so it is the `{e}` of the dictation.log line at tool.rs:143."},
  {"s": "not a directory", "c": "NOT-RENDERED", "why": "Dictation slice 1 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool is the same executable started with `--richos-dictation` (dictation/tool.rs), a separate process whose Tauri builder has no window, no plugin and no command; slice 1 has no screens (dictation/mod.rs), so nothing it says reaches this webview. The `{why}` of `ipc::prepare_dir`'s refusal (ipc.rs:70); see the row above: a dictation.log line through tool.rs:143."},
  // ---- DICTATION, THE SHEET'S COMMANDS (dictation plan slice 2; `dictation_app.rs`). -----
  {"s": "F{key} is not a key RichScribe can use", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  {"s": "System Settings did not open ({status})", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  {"s": "RichScribe has not started in this window yet", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  {"s": "macOS could not be asked for the microphone", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  {"s": "{accuracy} is not an accuracy RichScribe offers", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  {"s": "{pane} is not a pane RichScribe opens", "c": "NOT-RENDERED", "why": "Dictation plan slice 2 (`dictation_app.rs`): an Err a Dictation sheet command returns for a call the window never makes (a value outside its own controls) or a macOS refusal. `dictation.js` `call()` logs it to the console and draws nothing; the sheet keeps showing the state it read."},
  // ---- DICTATION: THE SETTINGS ROW AND THE SHEET (round 19 and its more lines; dictation plan slice 2; `dictation.js`). -----
  {"s": "<div class=\"dict-card\"><span class=\"dict-spine\"></span> <div class=\"dict-card-main\"><h3 class=\"dict-card-title\">Dictate in any app</h3><p class=\"dict-card-sub\" id=\"dict-state\"></p></div> <button class=\"dict-switch\" id=\"dict-switch\" type=\"button\" role=\"switch\" data-act=\"toggle-on\" aria-checked=\"\" aria-label=\"Dictate in any app\"></button></div>", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`): the switch's card. Its line (#dict-state) is classified on its own, row by row below; the switch (#dict-switch) is the control."},
  {"s": "<div class=\"dict-key-row\"><p class=\"dict-key-say\"> Pick one you rarely use.</p><button class=\"dict-btn dict-btn-quiet\" id=\"dict-capture\" type=\"button\" data-act=\"capture\">Press a different key</button></div>", "c": "CONTROL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: the line under the key strip and Press a different key (#dict-capture). tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<div class=\"dict-key-wait\"><span class=\"dict-key\" aria-hidden=\"true\">?</span><p class=\"dict-key-say\"><b>Press the key you want to use.</b> Esc to cancel.</p><button class=\"dict-btn\" id=\"dict-capture-cancel\" type=\"button\" data-act=\"capture-cancel\">Cancel</button></div>", "c": "ACTIONABLE", "control": "#dict-capture-cancel", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 11: key capture waits for the key he presses on his keyboard; Cancel is beside it and Esc cancels. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<p class=\"dict-copy-note\" id=\"dict-copy-note\"><span><b>Works only while RichOS is open.</b> When you quit RichOS, RichScribe stops until you open it again.</span></p>", "c": "INFORMATIONAL", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 2: every copy until the login start (slice 5) is built; says only what he sees. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<p class=\"dict-feedback\" id=\"dict-feedback\" role=\"status\"><span>RichScribe is on. Try it in the box on the right or in any app.</span></p>", "c": "ACTIONABLE", "control": "#dict-try", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 10: both allowed; Try it here is beside it, the cursor already in it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<p class=\"dict-key-say is-soft\">Any function key works, F1 to F19.</p>", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 11: under the waiting key. tests/dictation.js renders it in both themes with contrast computed."},
  {"s":"<section class=\"dict-sec\"><div class=\"dict-sec-h\"><h4 class=\"dict-sec-t\" id=\"dict-acc-h\">Accuracy</h4></div> <div class=\"dict-choice\" role=\"radiogroup\" aria-labelledby=\"dict-acc-h\"> <button class=\"dict-opt\" type=\"button\" role=\"radio\" data-act=\"accuracy\" data-v=\"accurate\" aria-checked=\"\"><span class=\"dict-radio\"></span><span><span class=\"dict-opt-t\">More accurate</span><span class=\"dict-opt-s\">Gets names and jargon right more often. With automatic cleanup on Apple silicon, RichScribe downloads a 630 MB model to transcribe while you speak.</span></span></button> <button class=\"dict-opt\" type=\"button\" role=\"radio\" data-act=\"accuracy\" data-v=\"fast\" aria-checked=\"\"><span class=\"dict-radio\"></span><span><span class=\"dict-opt-t\">Faster</span><span class=\"dict-opt-s\">Your words appear in about half a second. Names are misheard a little more often.</span></span></button> </div></section>","c":"CONTROL","why":"Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: Accuracy, the two choices (More accurate, Faster) and Saved. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<section class=\"dict-sec\"><div class=\"dict-sec-h\"><h4 class=\"dict-sec-t\">What macOS asks you for</h4><span class=\"dict-sec-note\">Once, when you turn it on.</span></div> <div class=\"dict-perm\" data-perm=\"microphone\"><span class=\"dict-perm-ic\"></span><span><span class=\"dict-perm-t\">Microphone</span><span class=\"dict-perm-s\">So I can hear you, only while you dictate.</span></span><span class=\"dict-perm-state\"></span></div> <div class=\"dict-perm\" data-perm=\"accessibility\"><span class=\"dict-perm-ic\"></span><span><span class=\"dict-perm-t\">Accessibility</span><span class=\"dict-perm-s\">So I can type your words where your cursor is, in any app.</span></span><span class=\"dict-perm-state\"></span></div></section>", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: the two permission rows; each row's state is classified on its own below. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<section class=\"dict-sec\"><div class=\"dict-sec-h\"><h4 class=\"dict-sec-t\">Your key</h4><span class=\"dict-sec-note\">Tap once to start, once more to stop. Nothing to hold down.</span></div>", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: the section's heading, completed by the key strip or the waiting key. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"dict-perm-no\">Not allowed</span><button class=\"dict-btn\" type=\"button\" data-act=\"open-sys\" data-pane=\"\">Open System Settings</button>", "c": "ACTIONABLE", "control": "#dictation-sheet [data-act=\"open-sys\"]", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 12: a permission refused, with Open System Settings beside it on the right pane. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"dict-perm-wait\"><span class=\"dict-ring\" aria-hidden=\"true\"></span>macOS is asking you</span>", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), states 7 to 9: macOS's own prompt or System Settings is up; the sheet says so and waits. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"dict-perm-wait\">Asked when you turn it on</span>", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: nothing has been asked yet. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "<span class=\"dict-who\"></span> is hiding your keys from other apps, so can't reach me.", "c": "FRAGMENT", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4 named: completed by the app macOS names and the key, then the fix sentence. INFORMATIONAL as a whole: the fix is in the other app. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Allow both permissions on the left to try it here.", "c": "ACTIONABLE", "control": "#dict-switch", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`): Try it here's placeholder while dictation is on and a permission is not allowed; the permission rows on the left carry Open System Settings when refused, and macOS's own prompt answers otherwise; the switch is always beside it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Another app is hiding your keys, so can't reach me.", "c": "FRAGMENT", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4 unnamed: completed by the key, then the fix sentence. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Click here, tap and say something.", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 10: Try it here's placeholder, completed by the key's name. ACTIONABLE as a whole: the box (#dict-try) is the control. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Command, Option, Control and Shift can't be used: anything you type while one is down would set off shortcuts. Use a function key, F1 to F19.", "c": "ACTIONABLE", "control": "#dict-capture-cancel", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 11: a modifier refused while the key capture waits; he presses another key, or Cancel beside it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "RichScribe is off. Turn it on in Settings, under RichScribe.", "c": "ACTIONABLE", "control": "#set-btn", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`): the off notice when his key is pressed in RichOS's window with dictation off; Settings is always on screen. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "RichScribe now starts and stops with F.", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 11: the notice after a key is chosen, completed by its number. INFORMATIONAL as a whole. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Needs a permission", "c": "ACTIONABLE", "control": "#set-dictation-open", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 5: the Settings row's line; the row itself opens the sheet that asks. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Not working yet: macOS has not allowed the microphone.", "c": "ACTIONABLE", "control": "#dictation-sheet [data-act=\"open-sys\"][data-pane=\"microphone\"]", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 12 for the microphone: Open System Settings is in the microphone's row. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Not working yet: macOS has not let me type into other apps.", "c": "ACTIONABLE", "control": "#dictation-sheet [data-act=\"open-sys\"][data-pane=\"accessibility\"]", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 12: Open System Settings is in the Accessibility row. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Off. Turn it on to type with your voice in Mail, Slack, your browser, anywhere.", "c": "ACTIONABLE", "control": "#dict-switch", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: the switch is beside it. tests/dictation.js renders it in both themes with contrast computed."},
  // The Settings row's "Starting" (dictation.js `rowLine`, while no tool holds the key yet) is one
  // word, under the scraper's twelve-character floor (lib/state-strings.js), so it carries no row;
  // the sheet's own line for that moment is "Starting dictation\u2026" no longer: it says nothing until
  // a tool holds the key (recheck finding 6).
  {"s": "Not working yet: the key is not being watched. Turn the switch off and on again.", "c": "ACTIONABLE", "control": "#dict-switch", "fixture": null, "why": "Recheck finding 6 (2026-10-08, `dictation.js`): the sheet never says On without a tool that holds the key and watches it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Not working yet", "c": "ACTIONABLE", "control": "#set-dictation-open", "fixture": null, "why": "Recheck finding 6 (2026-10-08, `dictation.js` `rowLine`): the Settings row's line, with attention, while a tool holds the key but its key tap is not made; the row itself (#set-dictation-open) opens the sheet, whose line names the fix (Turn the switch off and on again) beside the switch. tests/dictation.js renders it with attention in both themes."},
  {"s": "You can try it here once RichScribe has started.", "c": "INFORMATIONAL", "why": "The try box's placeholder while no tool holds the key yet (recheck finding 6, 2026-10-08, `dictation.js`). tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "On. Tap in any app, talk and tap it again.", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 10: the switch's line, completed by the key's name. INFORMATIONAL as a whole. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "On. Tap to talk", "c": "FRAGMENT", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 5: the Settings row's line, completed by the key's name. INFORMATIONAL as a whole. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Paused: an app is hiding your keys", "c": "INFORMATIONAL", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4 unnamed in the Settings row; the fix is in the other app, and the row opens the sheet that says it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Paused: is hiding your keys", "c": "FRAGMENT", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4 named in the Settings row, completed by the app's name. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Quitting fixes it.", "c": "FRAGMENT", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4's fix, completed by the app's name. INFORMATIONAL as a whole: the fix is in the other app. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Quitting the app where you last typed a password usually fixes it.", "c": "INFORMATIONAL", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4's fix with no app name; the fix is in another app, so there is no control in this view. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "That key types text. Use a function key, F1 to F19.", "c": "ACTIONABLE", "control": "#dict-capture-cancel", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 11: a typing key refused while the key capture waits; he presses another key, or Cancel beside it. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "This box is only for trying. Your words go wherever your cursor is.", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 10: under Try it here. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Turn RichScribe on to try it here.", "c": "ACTIONABLE", "control": "#dict-switch", "fixture": null, "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 6: Try it here's placeholder; the switch is in the same sheet. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Waiting for macOS", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 5: the Settings row's line while macOS's prompt or System Settings is up. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Waiting for you to allow Accessibility&hellip;", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), states 8 and 9: the sheet waits for macOS's prompt or System Settings, reading it once a second. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "Waiting for you to allow the microphone&hellip;", "c": "INFORMATIONAL", "why": "Round 19 (richos-hq design/mockups/rounds/round-19/dictation.html, dictation plan slice 2, `dictation.js`), state 7: macOS's microphone prompt is up. tests/dictation.js renders it in both themes with contrast computed."},
  {"s": "You can try it here once your keys are back.", "c": "INFORMATIONAL", "why": "Round 19's more lines (richos-hq design/mockups/rounds/round-19/dictation-more-lines.html, the CEO's wording of 2026-10-08, dictation plan slice 2, `dictation.js`), line 4: Try it here's placeholder while another app hides keys. tests/dictation.js renders it in both themes with contrast computed."},

  // Dictation slice 3: the bar, the menu bar menu, and the tool's new operator lines.
  {"s": "</b> is hiding your keys from other apps, so", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Iris's line 4 (secure-bar) after the app's name."},
  {"s": "<button class=\"sb-item\" type=\"button\" role=\"", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Composite markup for one menu row; each row's label is classified on its own."},
  {"s": "<div class=\"dh is-problem\" data-problem=\"", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Composite markup that wraps every problem line; each line is classified on its own."},
  {"s": "<div class=\"dh is-write\"><span class=\"dh-orb\"></span><span class=\"dh-label\">Writing it down…</span></div>", "c": "INFORMATIONAL", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. State 15, while whisper-cli runs; nothing to do."},
  {"s": "<div class=\"dov-notice\">RichScribe is off.</div>", "c": "INFORMATIONAL", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19's notice after Turn dictation off in the menu bar menu; the tool then ends."},
  {"s": "Another app is hiding your keys, so", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Iris's line 4 with no app name (secure-bar-anon), before its key cap."},
  {"s": "I can't hear anything. Check that your microphone is on.", "c": "ACTIONABLE", "control": "the microphone itself (hardware or the Mac's Sound input), then the dictation key, named on the bar in a key cap (`#dhud .dov-kcap`): tapping it starts a new dictation", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19 PROBLEMS.nosound. The fix is outside RichOS (a muted or unplugged microphone); the bar names it and the key tries again."},
  {"s": "I can't type into other apps yet, so I copied your words.", "c": "ACTIONABLE", "control": "#fixIt", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19 PROBLEMS.ax; its Fix it (`#fixIt`) opens RichOS on the Dictation sheet."},
  {"s": "I didn't catch anything. Tap", "c": "ACTIONABLE", "control": "the dictation key, named on the bar in a key cap (`#dhud .dov-kcap`): tapping it starts a new dictation", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19 PROBLEMS.short, word for word; tests/dictation-overlay.js renders it with contrast computed in both themes."},
  {"s": "I need the microphone to hear you.", "c": "ACTIONABLE", "control": "#fixIt", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19 PROBLEMS.mic; its Fix it (`#fixIt`) opens RichOS on the Dictation sheet (tool.rs `UiEvent::FixIt`, come-forward)."},
  {"s": "I'm still downloading the voice AI. Try again in a few minutes.", "c": "ACTIONABLE", "control": "the dictation key, named on the bar in a key cap (`#dhud .dov-kcap`): tapping it starts a new dictation", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Iris's line 5a (round 19 dictation-more-lines.html, desk-nomodel), shown at the tap when neither speech model is on the Mac; the download runs by itself and the key tries again."},
  {"s": "No text box was selected, so I copied your words. Press", "c": "ACTIONABLE", "control": "Command-V, named on the bar in a key cap (`#dhud .dov-kcap`): the words are on the clipboard", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Round 19 PROBLEMS.nofield (state 18)."},
  {"s": "Sorry, I couldn't write that down. Tap", "c": "ACTIONABLE", "control": "the dictation key, named on the bar in a key cap (`#dhud .dov-kcap`): tapping it starts a new dictation", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Iris's line 5b (desk-nowrite): whisper-cli failed or passed its bound."},
  {"s": "Turn RichScribe off", "c": "CONTROL", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Round 19 state 17's row; it IS the control."},
  {"s": "Turn RichScribe on", "c": "CONTROL", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Round 19 state 17's row when off; it IS the control."},
  {"s": "Turn it on to type with your voice.", "c": "ACTIONABLE", "control": ".sb-item[data-act=onoff]", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Round 19 state 17's line when dictation is off; Turn dictation on is the row beneath it."},
  {"s": "and say it again.", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. Line 5b after its key cap."},
  {"s": "can't reach me. Quitting", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Iris's line 4 after its key cap, before the app's name."},
  {"s": "can't reach me. Quitting the app where you last typed a password usually fixes it.", "c": "ACTIONABLE", "control": "the named app's own Quit, outside RichOS (Secure Event Input belongs to that app); Dictation settings… (`.sb-item[data-act=settings]`) sits in the same menu", "fixture": null, "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Iris's line 4 with no app name, word for word."},
  {"s": "dictation could not be turned off: {why}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the accuracy could not be saved: {why}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the bar could not be told what to show: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the menu bar item could not change its picture: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the menu could not be drawn: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the panel class could not be made", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "the {label} window could not be reached: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},
  {"s": "to paste them.", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's bar (ui/dictation-bar.js), a window of the tool's own over whatever app is in front, never this webview's DOM. The no-text-box line after its Command-V key cap."},
  {"s": "to start and again to stop.", "c": "FRAGMENT", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool's menu bar menu (ui/dictation-menu.js), a window of the tool's own under its menu bar item. Round 19 state 17's line after 'Tap' and its key cap."},
  {"s": "{} window stays a plain window: {why}", "c": "NOT-RENDERED", "why": "Dictation slice 3 (richos-hq docs/plans/2026-10-08-dictation-anywhere.md rev 2): the dictation tool (dictation/tool.rs, bar.rs, appkit.rs, menubar.rs) is a separate process; this is a dictation.log line (`log::line`), never shown to anyone. It names what failed so the log says why a window, the menu bar item or a menu choice did nothing."},

  // Dictation slice 5 and the reviews (the ways in ship; the tool outlives the app; voice mode
  // and dictation share one microphone): the bar's one new line, voice mode's refusal, and the
  // tool's new log lines.
  {"s": "Voice mode is still listening, so I didn't start. Tap", "c": "ACTIONABLE", "control": "the dictation key, named on the bar in a key cap (`#dhud .dov-kcap`): tapping it starts a new dictation", "fixture": null, "why": "Dictation plan section 2 (one microphone; review finding 2, `dictation-bar.js` PROBLEMS['voice-still-listening']): the dictation tool's bar, a window of the tool's own over whatever app is in front, never this webview's DOM. His key was tapped while voice mode held the microphone, so no dictation started; the key tries again once voice mode is off, which the ◉ button in RichOS's window ends. tests/dictation-overlay.js renders the bar's problem lines with contrast computed in both themes."},
  {"s": "again in a moment.", "c": "FRAGMENT", "why": "Dictation plan section 2 (`dictation-bar.js` PROBLEMS['voice-still-listening']): the voice-still-listening line after its key cap."},
  {"s": "RichScribe is still listening; tap its key to finish, then try again", "c": "ACTIONABLE", "control": "#talk-toggle", "fixture": "shell", "why": "Dictation plan section 2 (review finding 2, `start_voice_capture`, main.rs): his dictation was told to finish and did not within 3 s (`dictation_app::Link::finish`), so voice mode did not open beside it rather than send his dictated words to Rich. `enterVoiceMode` (main.js) renders the Err through `richVoiceSays` in the conversation, in text mode. The key is named on the dictation bar's key cap, still on screen because the dictation is still listening; ◉ (#talk-toggle) is the retry, beside the composer."},
  {"s": "another copy's change could not be saved: {why}", "c": "NOT-RENDERED", "why": "Dictation slice 5 (recheck finding 2, dictation/tool.rs:822): the dictation tool is a separate process; a dictation.log line (`log::line`) when another copy of RichOS's `change` could not be written to dictation.json. The settings the tool holds stay as they were; the copy that asked already logged its own refusal."},
  {"s": "menu bar item event: {} at {at}", "c": "NOT-RENDERED", "why": "Dictation slice 5 (fourth review, finding 2, dictation/menubar.rs:47): a dictation.log line (`log::line`) for every press, release or enter of the menu bar item, with where the item was, so a click that opened nothing says whether anything reached the item. Never shown to anyone."},
  {"s": "the activation watch class could not be made", "c": "NOT-RENDERED", "why": "Dictation slice 5 (dictation/appkit.rs:329): `watch_activation`'s Err when the Objective-C class that hands activations back cannot be registered; the tool's `setup` writes it to dictation.log (`log::line`, tool.rs:491) and goes on without the watch. Never shown to anyone."},
  {"s": "the engine at {} has no verified runtime ({e}); PATH and Homebrew are tried at the first dictation", "c": "NOT-RENDERED", "why": "Dictation slice 5 (a launchd start, dictation/tool.rs:189): `resolve_runtime_bin_alone`'s answer for a tool no app started, written to dictation.log at boot (tool.rs:328) so which whisper-cli it will use is never a guess. Never shown to anyone; a dictation that then finds no whisper-cli shows the bar's own could-not-write line."},
  {"s": "the writing worker could not start: {e}", "c": "NOT-RENDERED", "why": "Dictation slice 5 (dictation/tool.rs:1163): the thread that runs whisper-cli could not be spawned; a dictation.log line (`log::line`). The session is finished with `Problem::CouldNotWrite`, whose bar line (Sorry, I couldn't write that down) is classified above and carries the key that tries again."},
  {"s": "could not start suite memory WebKit attribution: {error}", "c": "NOT-RENDERED", "why": "RichScribe records this publisher startup failure in dictation.log. RichDoctor marks memory readings with missing WebKit ownership as partial."},
  {"s": "{LOCK_NAME} could not be locked: {}", "c": "NOT-RENDERED", "why": "Dictation slice 5 (review finding 3, dictation/store.rs:121): `store::lock`'s Err when `flock` on dictation.lock fails. Every reader of it is a log: the tool writes it to dictation.log (tool.rs:822), the app's `dictation_app` prints it with `eprintln!` (dictation_app.rs:315, :410, :470) or returns it as a sheet command's Err, which `dictation.js` `call()` logs to the console and draws nothing of, and Rich's offer (`dictation_offer::mark_shown`) prints it with `eprintln!` (dictation_offer.rs:66)."},
  {"s": "and it stays open beside us.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of Rich's question in the Rich panel: \"I've noted that you were in <window>, and it stays open beside us.\""},
  {"s": ", because RichOS isn't signed in to a GitHub account of yours", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The From line after \"the RichOS reporting account\"."},
  {"s": ", which can't take messages yet, so we're talking here.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of Rich's question in the Rich panel for a conversation that cannot take messages."},
  {"s": "; point at one to see what it replaced.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of the left-out line under the sheet."},
  {"s": "Added that to", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line after a change told to him: \"Added that to <section>, above.\""},
  {"s": "I've noted that you were in", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of the second sentence of Rich's question."},
  {"s": "I've noted that you were on", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of the second sentence of Rich's question."},
  {"s": "It still waits for you to send it.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of \"Added that to <section>, above.\" while the report has not been sent; the Send report button is on the card above."},
  {"s": "The report changed, so it waits for you to send it again.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of \"Added that to <section>, above.\" for a report that was waiting to send; Send report is on the card above."},
  {"s": "It's issue #", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Inside Rich's line after a report went out, before the issue number."},
  {"s": "Sent. It's issue #", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line after Send, before the issue number and the account it was filed from."},
  {"s": "I sent your bug report.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when a waiting report went out by itself for a reason other than the two named ones."},
  {"s": "You're back online, so I sent your bug report.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when a waiting report went out by itself after the Mac was offline."},
  {"s": "GitHub is answering again, so I sent your bug report.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when a waiting report went out by itself after GitHub did not answer."},
  {"s": "Open issue #", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The sent card's link, before the issue number; the link is the control."},
  {"s": "Stands in for “", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of the stand-in tooltip, before the words it replaced."},
  {"s": "Stands in for", "c": "FRAGMENT", "why": "Bust a bug (nightly 48's walk, D23; bug-report.js). The start of the tooltip of a stand-in whose replaced words the app was not told, before its kind (\"a person's name\")."},
  {"s": "This Mac wouldn't open the issue. It's at", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). A notice when /usr/bin/open refused the issue's page, before its address (the link the relay answered with, on either GitHub address of RichOS); the address is the way there."},
  {"s": "Your bug report went out: issue #", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The notice when a waiting report went out by itself, before the number."},
  {"s": "filed from the RichOS reporting account, because RichOS isn't signed in to a GitHub account of yours.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of Rich's line after a report went out from the reporting account."},
  {"s": "filed from your GitHub account, @", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The end of Rich's line after a report went out from the user's own account (once RichOS can sign in to GitHub), before the login."},
  {"s": "your GitHub account,", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The From line for the user's own GitHub account, before the login."},
  {"s": "the RichOS reporting account", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The From line's account and the sent card's \"filed from\"."},
  {"s": "a RichOS window", "c": "FRAGMENT", "why": "Bust a bug (review rv-20261010T081721Z-66ba5386-a4d1 finding 2; bug-report.js openWindow). Where the user was, inside Rich's question, and the report's Where, for a dialog on screen that names no title."},
  {"s": "the RichOS window titled", "c": "FRAGMENT", "why": "Bust a bug (review rv-20261010T081721Z-66ba5386-a4d1 finding 2; bug-report.js openWindow). The report's Where for a dialog on screen, before its title."},
  {"s": "a RichOS screen", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for a screen Bust a bug does not name, inside \"<place>. It was on screen when the report was started.\""},
  {"s": "a company's page", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, inside Rich's question."},
  {"s": "a company's page, with its conversations", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for a company's page."},
  {"s": "a conversation that isn't filed under a company yet, where sending is off", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for a conversation with no company."},
  {"s": "a conversation, the main RichOS screen", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for a conversation."},
  {"s": "the Corrections window", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for Corrections."},
  {"s": "the Feedback window", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for Feedback."},
  {"s": "the Search window", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for Search."},
  {"s": "the company picker", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, in Rich's question and the panel's header."},
  {"s": "the home screen", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, in Rich's question and the panel's header."},
  {"s": "the opening screen", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, in Rich's question and the panel's header, when Bust a bug is pressed on the held opening screen."},
  {"s": "the opening screen RichOS shows as it starts", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for the held opening screen."},
  {"s": "the home screen, with a button for each company", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for the home screen."},
  {"s": "the memory folder window", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, in Rich's question and the panel's header."},
  {"s": "the setup window", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Where the user was, in Rich's question and the panel's header."},
  {"s": "the window that asks where RichOS keeps what it is told", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for the memory folder window."},
  {"s": "the window that asks which company a new conversation belongs to", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for the company picker."},
  {"s": "the window that sets RichOS up", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The report's Where for the setup window."},
  {"s": "this company's page", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The Rich panel's header on a company's page."},
  {"s": "Bust a bug, with Rich", "c": "CONTROL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The Rich panel's accessible name."},
  {"s": "Close the bug report panel", "c": "CONTROL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The Rich panel's close button's accessible name."},
  {"s": "You said aloud", "c": "CONTROL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The screen-reader label on the user's spoken answer, in the slot where a typed one says \"You said\"."},
  {"s": "What went wrong? Tell me in your own words, typed or out loud. Say where it happened if it wasn't here.", "c": "ACTIONABLE", "control": "#input, #bugdock-input, #bug-never-mind", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's question. The composer (or the panel's own) takes the answer; Never mind is under the question."},
  {"s": "Tell Rich what went wrong…", "c": "ACTIONABLE", "control": "#input", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The composer's placeholder while Rich waits for the answer: the field it is in is the control."},
  {"s": "Tell Rich what to change or press Send…", "c": "ACTIONABLE", "control": "#input, #bug-send", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The composer's placeholder while the report waits: the field, and Send report on the card."},
  {"s": "Change any of the words above or tell Rich what to change.", "c": "ACTIONABLE", "control": "#bug-done", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). Shown while the sheet is editable in place; Done is on the card."},
  {"s": "Here's the report as I'd file it. Nothing goes out until you press Send. Anyone can read GitHub issues, so I left out names, company details and file paths.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). Rich's line above the new card: Send report, Change it and Cancel are on it."},
  {"s": "I couldn't change the report just now. Press Change it and change the words yourself or tell me again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The bridge failed on a change told to Rich; Change it is on the card."},
  {"s": "I couldn't save the report on this Mac, so nothing was sent. Press Send report to try again.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). bug_report_send failed to keep the report; Send report is back on the card."},
  {"s": "I couldn't write that up just now. Tell me again and I'll try once more.", "c": "ACTIONABLE", "control": "#input, #bugdock-input", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The bridge failed on the answer (Rich's own failure keeps the report unchecked on this Mac, review rv-20261009T162841Z-69294215-70e6); the composer takes it again."},
  {"s": "I couldn't open the microphone. Type it instead.", "c": "ACTIONABLE", "control": "#bugdock-input", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The Rich panel's talk button could not open the microphone; the panel's composer is back."},
  {"s": "This Mac is offline, so the report didn't go out. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll send it by myself as soon as you're back online and tell you here when it's gone.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). It goes out by itself (spawn_retry); Try now and Cancel report are on the card for anyone who wants them."},
  {"s": "GitHub isn't answering right now, so the report didn't go out. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll keep trying every few minutes and tell you here when it's filed.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). It goes out by itself; Try now and Cancel report are on the card."},
  {"s": "GitHub didn't accept the report from the RichOS reporting account, so it didn't go out. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll try again in a few minutes and tell you here when it's filed.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). Tried again by itself every ten minutes; Try now and Cancel report are on the card."},
  {"s": "The RichOS reporting account isn't set up on this Mac yet, so the report didn't go out. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll send it by myself once the account is set up and tell you here when it's filed.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The token is put in the keychain by whoever runs RichOS's reporting account, not the user; the report goes out by itself once it is there."},
  {"s": "GitHub still isn't answering. It stays saved here and I'll keep trying.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). A second failed attempt after Try now."},
  {"s": "Still offline. It stays saved here and goes out by itself when you're back online.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). A second failed attempt after Try now."},
  {"s": "It still didn't go out. It stays saved here and I'll keep trying.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). A second failed attempt after Try now, for the other reasons."},
  {"s": "Your bug report is saved on this Mac and goes out by itself when it can.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The notice when the Rich panel is closed while its report waits to send."},
  {"s": "I couldn't save your changes on this Mac, so they may be gone after a quit.", "c": "INFORMATIONAL", "why": "Bust a bug (CEO §156; bug-report.js). Rich's line when the user's hand changes could not be kept on this Mac (bug_report_keep_edit failed); nothing was sent and the card still stands."},
  {"s": "Your bug report is saved on this Mac, not sent and Bust a bug brings it back.", "c": "INFORMATIONAL", "why": "Bust a bug (CEO §156; bug-report.js). The notice when the Rich panel is closed over a written-up report card that is kept on this Mac."},
  {"s": "Waiting to send · saved on this Mac", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The waiting card's badge."},
  {"s": "Not sent yet", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The draft card's badge; Send report is beside it."},
  {"s": "Not sent yet · changed", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The badge after a change."},
  {"s": "Canceled · nothing sent", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The canceled card's badge."},
  {"s": "Canceled. Nothing was sent.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line after Cancel."},
  {"s": "No problem. Nothing was written up or sent.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line after Never mind."},
  {"s": "RichOS on GitHub, as an issue anyone can read", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The To line."},
  {"s": "Rich is changing the report…", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). While Rich folds a change into the report."},
  {"s": "Tell Rich what else to change…", "c": "ACTIONABLE", "control": "#input, #bugdock-input", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The composer's placeholder while Rich folds a change in: a further change typed there follows it (second review rv-20261009T102303Z-1c3dda1d-4c78, finding 3)."},
  {"s": "Taking it back to change it…", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The waiting card's badge while its copy is taken off this Mac to be changed; its actions return when the shell confirms (second review finding 2)."},
  {"s": "I couldn't cancel the report: it's still saved on this Mac and will go out by itself. Press Cancel report to try again.", "c": "ACTIONABLE", "control": "#bug-cancel", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The waiting copy could not be removed (second review finding 2); the waiting card is back with Cancel report on it."},
  {"s": "I couldn't take the report back to change it: it's still saved on this Mac and will go out by itself. Press Change it to try again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). The waiting copy could not be removed to change it (second review finding 2); the waiting card is back with Change it on it."},
  {"s": "I couldn't change the report just now, so it's still saved on this Mac as you sent it and will go out by itself. Press Change it and change the words yourself or tell me again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Bust a bug (CEO §156, review rv-20261102T003409Z-35b12ee9-35e9; bug-report.js). A change told to Rich on a waiting report that he could not make: its copy was held, never removed, and is put back waiting; the waiting card is back with Change it on it. tests/bug-report.js renders it."},
  {"s": "I couldn't save your changes on this Mac, so the report still waits to go out as you sent it. Press Done to try again.", "c": "ACTIONABLE", "control": "#bug-done", "fixture": null, "why": "Bust a bug (CEO §156; bug-report.js). Done after changing a waiting report by hand, when bug_report_keep_edit failed: the copy still waits as sent and the card stays open for changes with Done on it."},
  {"s": "RichOS couldn't take the report back to change it, so it's still waiting to send.", "c": "NOT-RENDERED", "why": "Bust a bug and Request a feature (CEO §156). bug_report_hold's Err when the waiting copy could not be read (src-tauri/src/bug_report.rs); the window shows its own line instead (\"I couldn't take the report back to change it…\" or the post's)."},
  {"s": "It had already gone out before I could cancel it.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when Cancel report found the report already filed (second review finding 2), before \"It's issue #<n> on GitHub, filed from …\"."},
  {"s": "It had already gone out, so it can't be changed.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when Change it found the report already filed (second review finding 2), before \"It's issue #<n> on GitHub, filed from …\"."},
  {"s": "Rich is checking…", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). While Rich writes the report up."},
  {"s": "this Mac would not open it: {e}", "c": "INFORMATIONAL", "why": "Bust a bug and Request a feature (bug-report.js). bug_report_open_issue's Err when /usr/bin/open could not be started at all (src-tauri/src/bug_report.rs), with the system's reason; the window shows it as a notice, and the address is in Rich's line above it."},
  {"s": "This Mac wouldn't open {what}. It's at {}.", "c": "NOT-RENDERED","why": "Bust a bug and Request a feature (round 21 and round 24; bug-report.js). bug_report_open_issue's Err (src-tauri/src/bug_report.rs), naming the issue or the idea; the window shows its own notice with the address instead."},
  {"s": "claude took too long", "c": "NOT-RENDERED", "why": "Bust a bug (round 21, CEO §115; bug-report.js). ask_rich's Err (src-tauri/src/bug_report.rs), logged; the report is kept on this Mac until Rich can check it (review rv-20261009T162841Z-69294215-70e6)."},
  {"s": "no section {:?}", "c": "NOT-RENDERED", "why": "Bust a bug (round 21, CEO §115; bug-report.js). bug_report_change's reason for not using Rich's answer, logged; nothing is added (review rv-20261009T162841Z-69294215-70e6)."},
  {"s": "I couldn't check this report for private details yet, because Claude didn't answer, so it isn't ready to send. It's saved on this Mac and I'll check it by myself as soon as Claude answers, then show it to you here.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line when Claude failed, timed out or answered with no report: nothing is offered for sending (review rv-20261009T162841Z-69294215-70e6 finding 2); Cancel report is under it."},
  {"s": "I've checked it now.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when he checked a report he could not check at first, before \"Here's the report as I'd file it…\"."},
  {"s": "I've checked the bug report you told me about earlier.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line in the Rich panel when he checked a report kept before a quit or a reload, before \"Here's the report as I'd file it…\"."},
  {"s": "Canceled. Nothing was sent and it's no longer saved on this Mac.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line after Cancel report on a report he could not check yet."},
  {"s": "I couldn't take the report off this Mac, so it's still saved here. Press Cancel report to try again.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). Cancel report on a report Rich could not check yet failed to take it off this Mac (bug_report_take_unchecked's Err in src-tauri/src/bug_report.rs, and the window's own line); Cancel report is offered again."},
  {"s": "Your bug report is saved on this Mac. As soon as Claude answers, Rich will check it and show it to you here.", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The notice when the Rich panel is closed while its report waits for Rich's check."},
  {"s": "nothing was sent", "c": "NOT-RENDERED", "why": "Bust a bug (round 21, CEO §115; bug-report.js). bug_report_send's Err for an attempt that returned nothing, which Outbox::send never does; the window draws its own line on any Err."},
  {"s": "Rich is checking your changes…", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). While Send is held for Rich's check of words the user changed by hand (review rv-20261009T174727Z-3007e320-578a finding 1): Rich's working line, and the card's badge meanwhile."},
  {"s": "I couldn't check your changes for private details yet, because Claude didn't answer, so I didn't send the report. It's saved on this Mac and I'll check it by myself as soon as Claude answers, then show it to you here.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). Rich's line when Claude could not check words the user changed by hand at Send (review rv-20261009T174727Z-3007e320-578a finding 1): nothing was sent, the words wait on this Mac, and Cancel report is beside it."},
  {"s": "I checked it again before sending and some of its words would go out differently from how the card showed them. Here it is exactly as it would go. Nothing goes out until you press Send.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Bust a bug (round 21, CEO §115; bug-report.js). At Send the issue as it would be posted differed from the card in some character (Rich's check of words changed by hand, the last scrub, or a title's backtick; reviews rv-20261009T174727Z-3007e320-578a and rv-20261009T190633Z-d9cdd913-9f1c): nothing was sent and the card is shown again as it would go, Send report on it."},
  {"s": "Waiting for Rich's check · saved on this Mac", "c": "INFORMATIONAL", "why": "Bust a bug (round 21, CEO §115; bug-report.js). On the report card, whose actions are on the card itself (`.bug-actions`). The badge while words the user changed by hand wait for Rich's check; Cancel report is in Rich's line beside it."},
  {"s": "I've checked your changes now.", "c": "FRAGMENT", "why": "Bust a bug (round 21, CEO §115; bug-report.js). The start of Rich's line when he checked words the user changed by hand that he could not check at Send, before \"Here's the report as I'd file it…\"."},
  // ---- Request a feature (CEO 2026-10-11, round 24; bug-report.js, settings-button.js) ----
  {"s": ", in case it's about this screen.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of Rich's question on a conversation: \"I've noted that you were on <conversation>, in case it's about this screen.\""},
  {"s": ", where anyone can read and upvote it", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of the idea card's To line, after the Ideas label."},
  {"s": "RichOS on GitHub, as a post in its Discussions, under", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of the idea card's To line, before the Ideas label."},
  {"s": "Anyone can read it and upvote it there.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of Rich's line after an idea was posted, before its link."},
  {"s": "It's in RichOS's Discussions on GitHub, under Ideas,", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Inside Rich's line after an idea was posted, before the account it was posted from."},
  {"s": "posted from the RichOS reporting account, because RichOS isn't signed in to a GitHub account of yours.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of Rich's posted line from the reporting account (round 21's words)."},
  {"s": "posted from your GitHub account, @", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich's posted line from the user's own account (once RichOS can sign in to GitHub), before the login."},
  {"s": "I posted your idea.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of Rich's line when a waiting idea was posted by itself for a reason other than the two named ones."},
  {"s": "You're back online, so I posted your idea.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of Rich's line when a waiting idea was posted by itself after the Mac was offline."},
  {"s": "GitHub is answering again, so I posted your idea.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of Rich's line when a waiting idea was posted by itself after GitHub did not answer."},
  {"s": "Anyone can read this", "c": "FRAGMENT", "why": "Bust a bug and Request a feature (bug-report.js). The heads-up after a private word went back into the card, before \"report\" or \"post\" and \"on GitHub.\"; Change it / Done edit it and Send report or Post idea is the user's to press anyway."},
  {"s": "Left out, because anyone can read", "c": "FRAGMENT", "why": "Bust a bug and Request a feature (bug-report.js). The start of the left-out line under the sheet, before \"GitHub issues\" or \"GitHub Discussions\" and the counted kinds."},
  {"s": "Nothing private was in it, so nothing was left out. Anyone can read", "c": "FRAGMENT", "why": "Bust a bug and Request a feature (bug-report.js). The left-out line when nothing was replaced, before \"GitHub issues.\" or \"GitHub Discussions.\"."},
  {"s": "it isn't in the report.", "c": "FRAGMENT", "why": "Bust a bug (bug-report.js). The end of a stand-in's tooltip on a bug report: \"Only you see this; it isn't in the report.\""},
  {"s": "it isn't in the post.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of a stand-in's tooltip on an idea: \"Only you see this; it isn't in the post.\""},
  {"s": "GitHub didn't let", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of Rich's line when GitHub refused the account (a token without permission to post in Discussions), before the account."},
  {"s": "post in RichOS's Discussions, so your idea wasn't posted. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll try again in a few minutes and tell you here when it's up.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The rest of Rich's line when GitHub refused the account; Try now, Change it and Cancel post are on the card."},
  {"s": "your GitHub account, @", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Inside Rich's refused line for the user's own account, before the login."},
  {"s": "Canceled · nothing posted", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The canceled idea's badge."},
  {"s": "Canceled. Nothing was posted and it's no longer saved on this Mac.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich's line after Cancel post on an idea he could not check yet."},
  {"s": "Canceled. Nothing was posted.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich's line after Cancel."},
  {"s": "No problem. Nothing was written up or posted.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich's line after Never mind."},
  {"s": "Close the feature request panel", "c": "CONTROL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The Rich panel's close button's accessible name while it holds an idea."},
  {"s": "Request a feature", "c": "CONTROL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The Settings row directly under Bust a bug (settings-button.js), and the Rich panel's title while it holds an idea."},
  {"s": "Got it. Your idea starts from this exact screen. Nothing leaves this machine until you say so.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Request a feature's acknowledgement on a page where nothing registered what it opens (settings-button.js lifted onto another page), as Bust a bug's is: nothing is asked of the user."},
  {"s": "Here's your idea as I'd post it. Nothing goes out until you press Post idea. Anyone can read GitHub Discussions, so I left out names, company details and file paths.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). Rich's line above the new card: Post idea, Change it and Cancel are on it."},
  {"s": "I checked it again before posting and some of its words would go out differently from how the card showed them. Here it is exactly as it would go. Nothing goes out until you press Post idea.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). At Post idea the words as they would be posted differed from the card; nothing was posted and the card is shown again as it would go, Post idea on it."},
  {"s": "I couldn't cancel the post: it's still saved on this Mac and will be posted by itself. Press Cancel post to try again.", "c": "ACTIONABLE", "control": "#bug-cancel", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The waiting copy could not be removed; the waiting card is back with Cancel post on it."},
  {"s": "I couldn't change the post just now. Press Change it and change the words yourself or tell me again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The bridge failed on a change told to Rich."},
  {"s": "I couldn't check your changes for private details yet, because Claude didn't answer, so I didn't post your idea. It's saved on this Mac and I'll check it by myself as soon as Claude answers, then show it to you here.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Changed words Rich could not check at Post idea wait on this Mac; Cancel post is in his line."},
  {"s": "I couldn't check your idea for private details yet, because Claude didn't answer, so it isn't ready to post. It's saved on this Mac and I'll check it by myself as soon as Claude answers, then show it to you here.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich could not check the idea; it waits on this Mac and Cancel post is in his line."},
  {"s": "I couldn't check your idea or save it on this Mac, so nothing was written up or posted. Tell me again and I'll try once more.", "c": "ACTIONABLE", "control": "#input, #bugdock-input", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The bridge failed on the answer; the panel's composer takes it again."},
  {"s": "I couldn't save your idea on this Mac, so nothing was posted. Press Post idea to try again.", "c": "ACTIONABLE", "control": "#bug-send", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). bug_report_send failed to keep the idea on this Mac."},
  {"s": "I couldn't take the post back to change it: it's still saved on this Mac and will be posted by itself. Press Change it to try again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The waiting copy could not be removed to change it; the waiting card is back with Change it on it."},
  {"s": "I couldn't change the post just now, so it's still saved on this Mac as you sent it and will be posted by itself. Press Change it and change the words yourself or tell me again.", "c": "ACTIONABLE", "control": "#bug-change", "fixture": null, "why": "Request a feature (CEO §156; bug-report.js). A change told to Rich on a waiting idea that he could not make: its copy was held, never removed, and is put back waiting; the waiting card is back with Change it on it."},
  {"s": "I couldn't save your changes on this Mac, so your idea still waits to be posted as you sent it. Press Done to try again.", "c": "ACTIONABLE", "control": "#bug-done", "fixture": null, "why": "Request a feature (CEO §156; bug-report.js). Done after changing a waiting idea by hand, when bug_report_keep_edit failed: the copy still waits as sent and the card stays open for changes with Done on it."},
  {"s": "I couldn't take your idea off this Mac, so it's still saved here. Press Cancel post to try again.", "c": "ACTIONABLE", "control": "#bug-unchecked-cancel", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Cancel post on an idea Rich could not check yet failed to take it off this Mac."},
  {"s": "I've checked the idea you told me about earlier.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The start of Rich's line in the Rich panel when he checked an idea kept before a quit or a reload."},
  {"s": "It still waits for you to post it.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of \"Added that to <section>, above.\" while the idea has not been posted; Post idea is on the card above."},
  {"s": "The post changed, so it waits for you to post it again.", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The end of \"Added that to <section>, above.\" for an idea that was waiting to post; Try now is on the card above."},
  {"s": "Not posted yet", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The idea card's badge; Post idea is beside it."},
  {"s": "Not posted yet · changed", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The badge after a change."},
  {"s": "Posted · in Ideas", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The posted idea's badge; the bulb lights beside it."},
  {"s": "Waiting to post · saved on this Mac", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). The waiting idea's badge."},
  {"s": "Open it on GitHub", "c": "CONTROL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The posted idea card's link to its discussion."},
  {"s": "Rich is changing the post…", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). While Rich folds a change into the idea."},
  {"s": "Tell Rich what to change or post it…", "c": "ACTIONABLE", "control": "#bugdock-input, #bug-send", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The panel composer's placeholder while the idea waits: the field, and Post idea on the card."},
  {"s": "Tell Rich your idea…", "c": "ACTIONABLE", "control": "#bugdock-input", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The panel composer's placeholder while Rich waits for the idea: the field it is in is the control."},
  {"s": "GitHub isn't answering right now, so your idea wasn't posted. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll keep trying every few minutes and tell you here when it's up.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). Posted by itself when GitHub answers again; Try now and Cancel post are on the card."},
  {"s": "The RichOS reporting account isn't set up on this Mac yet, so your idea wasn't posted. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll post it by myself once the account is set up and tell you here when it's up.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). Posted by itself once the reporting account's token is on this Mac; Try now and Cancel post are on the card."},
  {"s": "This Mac is offline, so your idea wasn't posted. Nothing is lost: it's saved on this Mac exactly as you approved it. I'll post it by myself as soon as you're back online and tell you here when it's up.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). On the idea's card, whose actions are on the card itself (`.bug-actions`). Posted by itself when the Mac is back online; Try now and Cancel post are on the card."},
  {"s": "This Mac wouldn't open your idea. It's at", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). A notice when /usr/bin/open refused the discussion's page, before its address (the link the relay answered with, on either GitHub address of RichOS); the address is the way there."},
  {"s": "What the user pictured", "c": "FRAGMENT", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). A heading of the idea's post (the core's `bug_report::BULLETED`), over its bulleted points."},
  {"s": "What would you like RichOS to do? Tell me in your own words, typed or out loud.", "c": "ACTIONABLE", "control": "#bugdock-input, #bug-never-mind", "fixture": null, "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). Rich's question. The panel's composer takes the answer; Never mind ends it."},
  {"s": "Your idea is posted in Ideas, on GitHub.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The notice when a waiting idea was posted by itself."},
  {"s": "Your idea is saved on this Mac and is posted by itself when it can.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The notice when the Rich panel is closed while its idea waits to post."},
  {"s": "Your idea is saved on this Mac, not posted and Request a feature brings it back.", "c": "INFORMATIONAL", "why": "Request a feature (CEO §156; bug-report.js). The notice when the Rich panel is closed over a written-up idea card that is kept on this Mac."},
  {"s": "Your idea is saved on this Mac. As soon as Claude answers, Rich will check it and show it to you here.", "c": "INFORMATIONAL", "why": "Request a feature (CEO 2026-10-11, round 24; bug-report.js). The notice when the Rich panel is closed while its idea waits for Rich's check."},

  // The Codex review switch (round 20.2, ruling §114, `codex-reviews.js`): the Settings row's
  // markup, the lapsed state's two lines and the unavailable switch's two hover titles.
  {"s":"<div class=\"set-rule\" role=\"presentation\"></div><section class=\"cx\" id=\"cx-row\" aria-labelledby=\"cx-name\"><div class=\"cx-head\"><div class=\"cx-name\" id=\"cx-name\"><span id=\"cx-title\">Let Codex review your team’s work</span><div class=\"cx-who\"><span id=\"cx-who\">Reviewing now: <b>Claude</b></span><span class=\"cx-info-wrap\" id=\"cx-info-wrap\"><button class=\"cx-info\" id=\"cx-info\" type=\"button\" aria-label=\"About Codex reviews\" aria-describedby=\"cx-tip-off\" aria-expanded=\"false\">","c":"ACTIONABLE","control":"#cx-switch","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the head of the Settings row's markup, assigned to innerHTML: its name (Let Codex review your team's work), Reviewing now: Claude, and the start of the ⓘ (About Codex reviews). Who reviews is his choice, and the switch that changes it (#cx-switch; pressing the name flips it too) sits at the end of the same row in every state. tests/codex-reviews.js renders every state and computes contrast in both themes."},
  {"s":"</button></span><div class=\"cx-tip\" id=\"cx-tip\" role=\"tooltip\" hidden><div data-st=\"off\" id=\"cx-tip-off\"><p class=\"cx-p\">Before your team’s finished work is accepted, a second AI reviews it. Claude does that now. Turn this on and Codex does it instead, so a model from a different company checks the work. If automatic cleanup is on in RichScribe, Codex can also clean up your text when Claude Code is unavailable.</p><div class=\"cx-aware\"><p><strong>Codex will read your team’s work,</strong> and each review uses a little of your Codex allowance.</p><p class=\"cx-unseen\">These reviews won’t show up in your ChatGPT or Codex app: no conversations or history appear there.</p></div></div><div data-st=\"on\" id=\"cx-tip-on\" hidden><p class=\"cx-p\">Codex reviews your team’s finished work before it’s accepted, through the Codex app on this Mac, signed in to ChatGPT. If automatic cleanup is on in RichScribe, Codex can also clean up your text when Claude Code is unavailable.</p><div class=\"cx-aware\"><p><strong>Codex reads your team’s work,</strong> and each review uses a little of your Codex allowance. Turn this off and Claude reviews it again.</p><p class=\"cx-unseen\">These reviews won’t show up in your ChatGPT or Codex app: no conversations or history appear there.</p></div></div><div data-st=\"missing\" id=\"cx-tip-missing\" hidden><p class=\"cx-p\">Before your team’s finished work is accepted, a second AI reviews it. Claude does that now. Codex could do it instead, so a model from a different company checks the work.</p><p class=\"cx-why\"><strong>The Codex app isn’t on this Mac.</strong> Once you install it and sign in to ChatGPT, this switch can be turned on.</p></div><div data-st=\"signedout\" id=\"cx-tip-signedout\" hidden><p class=\"cx-p\">Before your team’s finished work is accepted, a second AI reviews it. Claude does that now. Codex could do it instead, so a model from a different company checks the work.</p><p class=\"cx-why\"><strong>Codex isn’t signed in.</strong> Once you open the Codex app and sign in to ChatGPT, this switch can be turned on.</p></div><div data-st=\"lapsed\" id=\"cx-tip-lapsed\" hidden><p class=\"cx-p\">You turned this on, so Codex reviews your team’s work whenever it can.</p><p class=\"cx-why cx-warn\" id=\"cx-lapsed\"></p><p class=\"cx-p cx-unseen\">These reviews won’t show up in your ChatGPT or Codex app: no conversations or history appear there.</p></div></div></div></div><button class=\"sw\" id=\"cx-switch\" type=\"button\" role=\"switch\" aria-checked=\"false\" aria-labelledby=\"cx-title cx-who\" aria-describedby=\"cx-tip-off\"></button></div></section><div class=\"set-rule\" role=\"presentation\"></div>","c":"ACTIONABLE","control":"#cx-switch","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the rest of the row's markup: the ⓘ's tooltip, one block per state, and the switch. Off says Turn this on, on says Turn this off, and lapsed keeps the choice that can be turned off: each is #cx-switch beside it. Missing and signed out name the fix outside RichOS (install the Codex app, or sign in to ChatGPT in it), after which the same switch can be turned on; pressing it before that shakes it and opens this reason. tests/codex-reviews.js checks each state's words word for word, in both themes with contrast computed."},
  {"s":"<strong>The Codex app isn’t on this Mac right now,</strong> so Claude is reviewing in the meantime. Once you install it and sign in to ChatGPT, Codex takes over again.","c":"ACTIONABLE","control":"#cx-switch","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the lapsed state's line in the ⓘ's tooltip (#cx-lapsed) when he turned Codex on and the Codex app has since gone from this Mac. Installing it again is outside RichOS; Claude covers in the meantime. The control in the same view is the switch, still on and still usable, which turns the choice off. tests/codex-reviews.js renders the lapsed states."},
  {"s":"<strong>Codex isn’t signed in right now,</strong> so Claude is reviewing in the meantime. Sign in to ChatGPT in the Codex app and Codex takes over again.","c":"ACTIONABLE","control":"#cx-switch","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the lapsed state's line in the ⓘ's tooltip (#cx-lapsed) when he turned Codex on and Codex has since signed out. Signing in to ChatGPT in the Codex app is outside RichOS; Claude covers in the meantime. The control in the same view is the switch, still on and still usable, which turns the choice off. tests/codex-reviews.js check 'on, then signed out' renders it."},
  {"s":"Codex isn’t signed in","c":"ACTIONABLE","control":"#cx-info","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the unavailable switch's hover title when Codex is signed out and the choice is off. The fix (sign in to ChatGPT in the Codex app) is outside RichOS and is named in the ⓘ's tooltip beside it (#cx-info, the signedout block), which pressing the switch also opens."},
  {"s":"The Codex app isn’t on this Mac","c":"ACTIONABLE","control":"#cx-info","fixture":null,"why":"Round 20.2 (richos-hq design/mockups/rounds/round-20.2/, the CEO's approved design; his words, ruling §114: \"we should give the user a toggle/switch to manually enable that\", `codex-reviews.js`): the unavailable switch's hover title when the Codex app is missing and the choice is off. The fix (install the Codex app and sign in to ChatGPT) is outside RichOS and is named in the ⓘ's tooltip beside it (#cx-info, the missing block), which pressing the switch also opens."},
  {"s":"the app is still starting","c":"NOT-RENDERED","why":"The Codex watch sink's other reason (main.rs codex_sink: the app's state is not managed yet): the same log line in codex_watch.rs deliver_pending, `[richos] Codex watch: an entry waits for Rich (the app is still starting)`. Never sent to this webview."},
  // API-equivalent token spend (round 22.1, ruling §118, `spend.js`): its own screen and the Settings row.
  {"s":", some not recorded","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): a model mark's effort words when its requests recorded no effort (the app's own conversation streams none): stated, never guessed. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"1 agent working","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the live line: how many of Rich's agents are working now, from the quota service's own count. Nothing to do. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"</b> of them were read back from cache, which is what lets Rich keep the whole company in mind.</span></p><p class=\"sp-live\" id=\"spend-live\"><span class=\"working-dot\" aria-hidden=\"true\"></span><span class=\"lv\"></span></p></div></div>","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the tail of the tokens line and the live line's frame, which spend.js fills with who is working and the last request. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"</b>. Counted on this Mac from every request. <b>Not a bill.</b>","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the footer's tail after the price date. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"</span></p><div class=\"sp-figure sp-enter sp-e2\" id=\"spend-fig\" role=\"img\"></div><p class=\"sp-sub sp-enter sp-e3\"><span>What the same work would have cost at Claude’s API prices.</span><span><b>Billed by the API: nothing.</b> It ran on your Claude subscription.</span></p><div class=\"sp-enter sp-e3\">","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the Meter's figure and the two sentences under it (What the same work would have cost at Claude's API prices. / Billed by the API: nothing. It ran on your Claude subscription.), two lines as he asked. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"<div class=\"sp-meter\"><p class=\"sp-eyebrow sp-enter sp-e1\">API-equivalent token spend · <span id=\"spend-when\">","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the head of the Meter's markup: the eyebrow naming the screen, before its period words. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"<div class=\"sp-meter\"><p class=\"sp-eyebrow\">API-equivalent token spend</p><p class=\"sp-sub sp-counting\" role=\"status\"><span>Counting every request on this Mac.</span><span>The first count reads the whole history once.</span></p></div>","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the counting state, before the first read of the whole history is done. The app reads it on its own thread and the Meter replaces this the moment it is done; there is nothing to do and no partial figure is shown (round 22.1 draws no such state). tests/spend.js renders it and computes contrast in both themes."},
  {"s":"<div class=\"sp-seg\" data-m=\"","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the opening of a model mark's markup (the bar segment or the legend key), completed by its model and figures. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"<header class=\"sp-head\"><button class=\"sp-back\" id=\"spend-back\" type=\"button\"><svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"m15 18-6-6 6-6\"/></svg>Back</button><h1 class=\"sp-title\" id=\"spend-title\">API-equivalent token spend <span id=\"spend-title-when\"></span></h1><div class=\"sp-fresh\"><span class=\"sp-updated\" id=\"spend-updated\" aria-live=\"polite\"></span><button class=\"sp-refresh\" id=\"spend-refresh\" type=\"button\" aria-label=\"Refresh the numbers\"><svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M21 12a9 9 0 1 1-2.64-6.36\"/><path d=\"M21 3v6h-6\"/></svg>Refresh<span class=\"sp-new\" aria-hidden=\"true\"></span></button></div><div class=\"sp-period\" role=\"group\" aria-label=\"Period\" id=\"spend-period\"><button type=\"button\" data-p=\"today\" aria-pressed=\"false\">Today</button><button type=\"button\" data-p=\"week\" aria-pressed=\"false\">This week</button><button type=\"button\" data-p=\"month\" aria-pressed=\"true\">This month</button><button type=\"button\" data-p=\"all\" aria-pressed=\"false\">All time</button></div></header><div class=\"sp-body\" id=\"spend-body\"></div><footer class=\"sp-foot\"><span class=\"sp-wordmark\" id=\"spend-wordmark\"></span><p class=\"sp-foot-note\" id=\"spend-foot\"></p></footer>","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the screen's frame, assigned to innerHTML: Back, the title with its period, Updated, Refresh and the period control (Today, This week, This month, All time), the body and the footer. Every control in it acts on this screen; the figures come in below it. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"<p class=\"sp-key\" data-m=\"","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the opening of a model mark's markup (the bar segment or the legend key), completed by its model and figures. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"Brought up to date at","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the Updated time's tooltip, followed by the time of the snapshot. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"No agents working right now","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the live line: how many of Rich's agents are working now, from the quota service's own count. Nothing to do. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"Refresh the numbers","c":"CONTROL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the Refresh button's accessible name (with the time of the snapshot when requests have landed since), not a separate state. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"Refresh the numbers: new requests since","c":"CONTROL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the Refresh button's accessible name (with the time of the snapshot when requests have landed since), not a separate state. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"What the same work would have cost at Claude’s API prices as published on <b>","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the footer's head, before the price date. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"effort not recorded","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): a model mark's effort words when its requests recorded no effort (the app's own conversation streams none): stated, never guessed. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"tokens are counted but not priced: no single published price matches them.","c":"INFORMATIONAL","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the footer's note, after the count, when tokens could not be priced: a model with no published rate, or output a session reported only in total over requests on two of Haiku 5.5's cards. They are counted and left out of the dollars, never guessed. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"since the first request","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): All time's period words when nothing is on record yet, after the eyebrow. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"· last request","c":"FRAGMENT","why":"Round 22.1 (richos-hq design/mockups/rounds/round-22.1/, the CEO's chosen design; his words, ruling §118: \"That's needs to be its own screen/page.\", `spend.js`): the live line's middle, between the agents working and the last request's model, tokens and price in dollars. tests/spend.js renders it and computes contrast in both themes."},
  {"s":"button:not([disabled]), [href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex='-1'])","c":"NOT-RENDERED","why":"A CSS selector spend.js uses to give a Settings sheet that takes the Token spend screen's place the focus its own open() could not give it (round 22.1, ruling §118); never displayed."},

  // Rich's model rows in Preferences (round 23, ruling §119, `main.js` MODEL_NOTE / MODEL_TOAST
  // and `#md` in index.html; `set_lease_models` in src-tauri/src/main.rs). The rows are the
  // controls; the note and the toasts say what is true and ask nothing.
  {"s":", which is not recommended","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the tail `paintModelRows` and `modelToast` add to a row's sentence when its level is Max (\"Rich directs your team on Fable at max effort, which is not recommended.\"). Never renders alone."},
  {"s":"<div class=\"efw-scrim\"></div> <div class=\"efw-card\"> <div class=\"efw-top\"> <span class=\"efw-icon\" aria-hidden=\"true\"><svg viewBox=\"0 0 24 24\" width=\"26\" height=\"26\"><path d=\"M12 3.2 1.9 20.6h20.2L12 3.2Z\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linejoin=\"round\"/><path d=\"M12 9.6v5.2\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\"/><circle cx=\"12\" cy=\"17.6\" r=\"1.3\" fill=\"currentColor\"/></svg></span> <h3 class=\"efw-title\" id=\"efw-title\">WARNING!</h3> <span class=\"efw-where\"></span> </div> <div class=\"efw-body\" id=\"efw-body\"> <p class=\"efw-lead\">The Max effort level is <strong>NOT</strong> recommended for anything.</p> <p class=\"efw-why\">It has a strong tendency to yield less than great results and it does that at an extremely high cost.</p> <p class=\"efw-rec\"><span class=\"efw-check\" aria-hidden=\"true\"><svg viewBox=\"0 0 16 16\" width=\"16\" height=\"16\"><path d=\"M3.2 8.4 6.5 11.6 12.8 4.6\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg></span><span class=\"efw-rec-text\"></span></p> </div> <div class=\"efw-actions\"> <button type=\"button\" class=\"efw-keep\"></button> <button type=\"button\" class=\"efw-anyway\">Use Max anyway</button> </div> </div>","c":"CONTROL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the warning card `maxWarnDialog` builds when Max is newly chosen, caught as one literal: \"WARNING!\", \"The Max effort level is NOT recommended for anything.\", his reason, and its two buttons, the first (focused) going back to the recommended level and \"Use Max anyway\" keeping Max. Escape and a press outside the card are the first button. rich-model.js check 8 walks it."},
  {"s":"Careful work, checked as he goes.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY stu.high, what the high level means for the team's work, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Effort on , when he","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the warning card's `.efw-where` line with its model and row filled in (\"Effort on Fable, when he talks with you\"), saying which control the warning is about. Never renders alone."},
  {"s":"Extra care on hard work. Jobs take longer.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY stu.xhigh, what the xhigh level means for the team's work, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Fable and higher effort both use up your Claude limits faster. Each model keeps its own effort.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_COST, the second half of `#md-note` under the two rows in every state. It says what the choices cost and that each model has its own level; the rows and steps above are the controls and it asks nothing."},
  {"s":"Fable is more capable than Opus.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the start of EFFORT_TAIL, the note's ending kept for a build whose default model is not Fable. With Fable the default (CEO 2026-11-17) the note uses EFFORT_COST alone; it states a fact and asks nothing."},
  {"s":"Faster work, with some checking as he goes.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY stu.medium, what the medium level means for the team's work, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Generally not recommended.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_ABOVE, shown in the warning color before what a level means when that level is above the model's recommended one, also while the pointer previews it. A caution about the level shown; the steps beside it are the control."},
  {"s":"He thinks each reply through, so replies take longer.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY rich.high, what the high level means for the conversation, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"He thinks hard before every reply. Expect noticeable waits.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY rich.xhigh, what the xhigh level means for the conversation, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Higher effort is not always better and raising it is generally not recommended.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the second sentence of the line under the section's title (`#ef-rec`). His words: increasing the levels is generally not recommended. It explains the defaults and asks nothing."},
  {"s":"His fastest replies. He thinks briefly before each one.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY rich.low, what the low level means for the conversation, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Max, not recommended","c":"CONTROL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the accessible name of the Max step in each row's effort control (`.ef-step[data-l=max]`, role=radio), which carries a warning mark before anyone presses it."},
  {"s":"Not recommended for anything.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_MAX, his words, shown in the warning color before what Max means, chosen or previewed. A caution about the level shown; the steps beside it and the warning card are the controls."},
  {"s":"Quick replies, with a little more thought behind them.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY rich.medium, what the medium level means for the conversation, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Rich again, the default.","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): `modelToast`'s sentence for a row saved back to its default, with the row's words and its model and level filled in (\"Rich directs your team on Fable at medium effort again, the default.\"). Never renders alone."},
  {"s":"Rich on at .","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the row sentence of `#md-note` with the row's words, model and level filled in (\"Rich talks with you on Opus at low effort.\"). Never renders alone."},
  {"s":"Rich's effort for the model he is not on is saved for when you switch to it.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): `modelToast` when the only thing that changed is the level of a model neither row is on: the toast after Settings closes and the save succeeds. It reports what was saved and asks nothing."},
  {"s":"Rich's model and effort","c":"CONTROL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the title of the section (`#md-title`), which names both radio groups and their effort controls."},
  {"s":"Rich's model and effort could not be saved, so nothing changed.","c":"ACTIONABLE","control":"#set-btn","fixture":null,"why":"Round 23 (§119) and round 86.1: the toast when `set_lease_models` refuses after Settings closes (`commitModelChoice`'s catch). He can act on it: the Settings button, on screen in every view this toast can appear in, reopens the one Settings panel (round 27) with the rows put back to the saved choice, and closing it after picking again sends the save again."},
  {"s":"The defaults are the recommended levels for nearly all kinds of work.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the bold first sentence of the line under the section's title (`#ef-rec`), his words: the default levels are the recommended ones. It explains the controls below and asks nothing."},
  {"s":"The slowest jobs, at an extremely high cost and often less than great results.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY stu.max, what the max level means for the team's work, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"The slowest replies, at an extremely high cost and often less than great results.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY rich.max, what the max level means for the conversation, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Use , the recommended level","c":"CONTROL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the warning card's first button (`.efw-keep`) with the model's recommended level filled in (\"Use Low, the recommended level\"). It has the focus when the warning opens and goes back to that level."},
  {"s":"Work gets done fastest, with the least checking.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): EFFORT_SAY stu.low, what the low level means for the team's work, under that row's five steps (`.ef-say`). It describes the level shown or previewed; the steps above it are the control and it asks nothing."},
  {"s":"Your teammates keep their own models.","c":"INFORMATIONAL","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the last sentence of `#md-note` when a row has moved from its default and the team row is on Fable. It says teammates' own models are unaffected and asks nothing."},
  {"s":"is the default for both.","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the start of `#md-note` at the defaults, with the default model's name before it (\"Fable is the default for both.\"). Never renders alone."},
  {"s":"is the recommended level here, right for nearly all kinds of work.","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the warning card's `.efw-rec-text` line with the model's recommended level before it (\"Low is the recommended level here, right for nearly all kinds of work.\"). Never renders alone."},
  {"s":"unknown effort level: {level}","c":"NOT-RENDERED","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): `set_lease_models`'s refusal for a level name `EffortLevel::parse` does not know. The UI only ever sends one of the five levels (`effortCopy`), and `commitModelChoice`'s catch discards the error text and shows its own sentence, so this string never reaches the DOM."},
  {"s":"· not recommended","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the tail of a row's level name when Max is chosen or previewed (\"Max · not recommended\", `.ef-name`). Never renders alone."},
  {"s":"· recommended for","c":"FRAGMENT","why":"Round 86.1 (CEO 2026-11-17; richos-hq design/mockups/rounds/round-86.1): the tail of a row's level name at the recommended level of the model that is not the row's default, with the model's name after it (\"High · recommended for Opus\", `.ef-name`). Never renders alone."},
  {"s":"talks with you","c":"FRAGMENT","why":"Round 23 (§119): the bold part of the row label \"When he talks with you\" (`#md-rich-who`), which also names the `#md-rich` radio group. Never renders alone."},
  {"s":"directs your team","c":"FRAGMENT","why":"Round 23 (§119): the bold part of the row label \"When he directs your team\" (`#md-stu-who`), which also names the `#md-stu` radio group. Never renders alone."},
  {"s":"unknown model: {rich}","c":"NOT-RENDERED","why":"Round 23 (§119): `set_lease_models`'s refusal for a name `ModelChoice::parse` does not know. The UI only ever sends \"opus\" or \"fable\" (`modelValue`), and `commitModelChoice`'s catch discards the error text and shows its own sentence, so this string never reaches the DOM."},
  {"s":"unknown model: {stu}","c":"NOT-RENDERED","why":"Round 23 (§119): the same refusal for the directs-your-team row's name. Never reaches the DOM for the same reason: the UI sends only \"opus\" or \"fable\" and the catch shows its own sentence."},

  // Document search in the Tauri shell (search PRD v3.1; `src-tauri/src/doc_search.rs` and the
  // `--search-mcp` arm of main.rs). Two never reach a window, one is a tooltip, one cannot run.
  {"s":"Missing search endpoint","c":"NOT-RENDERED","why":"The same shape as `Missing status scope`: the standalone search MCP process (`--search-mcp`, Rich's search_documents tool) reports this on stderr when launched without its endpoint argument. A child of the running app, given the argument by native.rs; it is not displayed in the app."},
  {"s":"Search tool server: {error}","c":"NOT-RENDERED","why":"The `--search-mcp` child's stderr line when its stdio loop fails, the same machinery half as `status tool server:`. It never reaches the window; Rich's tool call fails and he says so in his own words."},
  {"s":"RichOS's storage settings could not be read.","c":"INFORMATIONAL","why":"Document search cannot resolve its storage when the machine settings are unreadable. The folder status also reports the error and the old document grant is revoked. Existing company, thread and conversation navigation remains usable."},
  {"s":"RichFinder's model is available on macOS only.","c":"UNREACHABLE","why":"`doc_search::make_embedder` on a target that is not macOS. RichOS ships for macOS only (`package-app.sh`), so no shipped build compiles this branch."},

  {"s": "Projects & Views", "c": "INFORMATIONAL", "why": "Groups RichDesktop projects and saved views in the search results."},

  // The search palette's Documents section, RichFinder and Require quoted text (search PRD
  // v3.1; the CEO's chosen design is richos-hq design/mockups/rounds/round-26/; `main.js`'s
  // search section and `#search-overlay` in index.html). The two checkboxes and the search
  // field are the controls; the status line and the notes say what is true.
  {"s":"Search companies, threads, conversations and documents…","c":"CONTROL","why":"#search-input placeholder (round 26)."},
  {"s":"Require quoted text","c":"CONTROL","why":"The label of the `#srch-strict` checkbox, and the bold words naming it in `#search-hint`."},
  {"s":"Meaning search with Qdrant, combined with the ordinary text search. Unchecked: text search only.","c":"CONTROL","why":"The tooltip of the RichFinder checkbox (`#srch-super`'s label). It describes the control."},
  {"s":"Text in double quotes must be present, word for word. Unchecked: quoted text is preferred, related wording still allowed.","c":"CONTROL","why":"The tooltip of the Require quoted text checkbox (`#srch-strict`'s label). It describes the control."},
  {"s":"Type what you remember, not the exact words. With","c":"FRAGMENT","why":"The opening of `#search-hint`, shown before anything is typed. The sentence as a whole tells him how the two checkboxes it names work, and both are in the same view."},
  {"s":"on, a document is found by what it is about; put text in double quotes and check","c":"FRAGMENT","why":"The middle of `#search-hint`, between the bold `RichFinder` and `Require quoted text`."},
  {"s":"when it has to be there word for word.","c":"FRAGMENT","why":"The end of `#search-hint`."},
  {"s":"No search folder configured","c":"INFORMATIONAL","why":"The status and Documents note when no folder is available. The adjacent Sources column explains the state and opens the folder settings."},
  {"s":"That company is no longer available.","c":"INFORMATIONAL","why":"The company was removed before its settings were saved. The other company controls remain available in the folder map."},
  {"s":"Rich in each company","c":"CONTROL","why":"The folder map section labels the company limit controls."},
  {"s":"A company limit only narrows your search folders.","c":"INFORMATIONAL","why":"The company settings explain how the global permission and the saved limit interact."},
  {"s":"All search folders","c":"INFORMATIONAL","why":"The company inherits the current global folder grant. The adjacent button edits that policy."},
  {"s":"Edit folder limit for","c":"FRAGMENT","why":"The first part of the button's accessible name. The company name completes it."},
  {"s":"Folders Rich can search in","c":"FRAGMENT","why":"The accessible label for one company's checkboxes, completed by its name."},
  {"s":"Sources · this search","c":"CONTROL","why":"The legend that labels the palette's per-query folder checkboxes."},
  {"s":"Change saved folders","c":"CONTROL","why":"The Sources column's button opens the folder map."},
  {"s":"Reading search folders…","c":"INFORMATIONAL","why":"The Sources column is waiting for the active folder list to arrive."},
  {"s":"folder was not searched.","c":"FRAGMENT","why":"The coverage note places the number of unavailable folders before this sentence ending."},
  {"s":"folders were not searched.","c":"FRAGMENT","why":"The plural ending of the coverage note for unavailable folders."},
  {"s":"Search folders cleared. Document results were removed.","c":"INFORMATIONAL","why":"Confirms the scope was cleared and old document results were removed."},
  {"s":"Your search folders changed. Previous document results were removed.","c":"INFORMATIONAL","why":"Confirms that documents shown under the previous scope were removed."},
  {"s":"Your search folders changed.","c":"INFORMATIONAL","why":"Confirms that the new folder scope applies to the current search."},
  {"s":"No folders are available for document search.","c":"ACTIONABLE","control":"#srch-source-settings","fixture":"search-no-folders","why":"Choose folders opens the folder map next to the state."},
  {"s":"No folders selected for this search.","c":"ACTIONABLE","control":"#srch-source-options input[type=checkbox]","fixture":"search-no-sources-selected","why":"The folder checkboxes widen the current query without saving new grants."},
  {"s":"No selected folders are available for this search.","c":"ACTIONABLE","control":"#srch-source-options input[type=checkbox]","fixture":"search-no-sources-selected","why":"The available folders can be selected in the column alongside the results."},
  {"s":"Uncheck a folder to narrow this search.","c":"ACTIONABLE","control":"#srch-source-options input[type=checkbox]","fixture":"search-empty","why":"The checkboxes narrow this query and leave saved folders unchanged."},
  {"s":"Companies, threads and conversations are still searched above.","c":"INFORMATIONAL","why":"The second line of the Documents note when the folder exists but cannot be read; the first line is the service's own reason. It says what still works and asks nothing."},
  {"s":"Reading the search folder…","c":"INFORMATIONAL","why":"The status line in the moment between launch and the folder having been read."},
  {"s":"Company memory is unavailable.","c":"INFORMATIONAL","why":"The authorized memory projection could not be read for this search."},
  {"s":"Reading company memory…","c":"INFORMATIONAL","why":"The palette reports that the authorized memory projection is being prepared."},
  {"s":"This record changed since you searched.","c":"INFORMATIONAL","why":"The current memory projection refused the result revision."},
  {"s":"This message changed since you searched.","c":"INFORMATIONAL","why":"The current ledger refused the result's previous message revision."},
  {"s":"result-item srch-hit srch-","c":"NOT-RENDERED","why":"CSS class prefix for a document or conversation result row."},
  {"s":"Text search ·","c":"FRAGMENT","why":"The status line with RichFinder unchecked: `Text search · N files`."},
  {"s":"RichFinder unavailable; showing text matches","c":"INFORMATIONAL","why":"The PRD's own words for the truthful fallback: RichFinder is checked, meaning search is unavailable, and the list is text search. The reason is the tooltip. It reports the effective mode and asks nothing; the checked preference is kept."},
  {"s":"The bundled search model failed its integrity check.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model could not start.","c":"INFORMATIONAL","why":"A missing local helper explains the word-search fallback."},
  {"s":"The local search model is busy.","c":"INFORMATIONAL","why":"An interactive lookup can return words while the model is occupied."},
  {"s":"The local search model is unavailable.","c":"INFORMATIONAL","why":"The model could not serve this search. The app can still return text matches."},
  {"s":"The local search model connection is unavailable.","c":"INFORMATIONAL","why":"The app retries the local connection and can still return word matches while meaning search is unavailable."},
  {"s":"The search index was stopped.","c":"NOT-RENDERED","why":"A background indexing callback can return this after its grant or app stops. The shell discards results from that retired service."},
  {"s":"The local search model could not answer.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model exited during startup.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model rejected the bounded input.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model rejected the input.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model response exceeded its limit.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model response status was invalid.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model response was incomplete.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model response was invalid.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model returned an invalid vector.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search model timed out during startup.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The search model resources are unavailable.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The search model socket path is too long.","c":"INFORMATIONAL","why":"A local search model failure can explain the word-search fallback in the status tooltip. It reports the failure and asks for no separate action."},
  {"s":"The local search tokenizer returned no tokens.","c":"UNREACHABLE","why":"The tokenizer branch checks that the input contains more tokens than the context window before removing its final token."},
  {"s":"RichFinder indexing ·","c":"FRAGMENT","why":"The status line while the meaning index is built: `RichFinder indexing · N of M files`, with the progress bar."},
  {"s":"RichFinder ready ·","c":"FRAGMENT","why":"The status line when meaning search is ready: `RichFinder ready · N files`."},
  {"s":"Index kept in","c":"FRAGMENT","why":"The status line's tooltip, followed by the index folder's path (the PRD: say where the index is kept)."},
  {"s":"meaning and words","c":"INFORMATIONAL","why":"The Documents heading's mode words with RichFinder in effect (round 26)."},
  {"s":"words only, RichFinder unavailable","c":"INFORMATIONAL","why":"The Documents heading's mode words when RichFinder is checked but unavailable: the effective mode, said where the results are."},
  {"s":"All eligible folders","c":"INFORMATIONAL","why":"The Settings row summarizes the saved search mode."},
  {"s":"Changes apply to the next search. No restart needed.","c":"INFORMATIONAL","why":"The Folder map explains when a saved change takes effect."},
  {"s":"Document search off","c":"INFORMATIONAL","why":"The Settings row reports that documents are excluded."},
  {"s":"Everything eligible is included.","c":"INFORMATIONAL","why":"The Folder map explains the scope of All eligible."},
  {"s":"Folders on this Mac","c":"CONTROL","why":"Accessible name of the folder inventory."},
  {"s":"Included by parent folder","c":"INFORMATIONAL","why":"An inherited folder has the access granted by its selected parent."},
  {"s":"Locked rows are never searched.","c":"INFORMATIONAL","why":"The Folder map explains why locked rows cannot be selected."},
  {"s":"Never searched ·","c":"FRAGMENT","why":"Precedes the reason a folder is locked."},
  {"s":"Nothing is searched until you choose. You can still find companies and chats.","c":"ACTIONABLE","control":".rf-folder-row input[type=checkbox]:not([disabled])","fixture":"search-folders-off","why":"The folder tree contains the selection controls next to the Off coverage card."},
  {"s":"Saved. Applies to the next search, no restart.","c":"INFORMATIONAL","why":"Confirms a folder setting was saved."},
  {"s":"Search folder settings could not be read.","c":"INFORMATIONAL","why":"The host does not reuse an older grant when saved folder settings are unreadable."},
  {"s":"Switch to Chosen folders to edit individual folders.","c":"UNREACHABLE","why":"All eligible disables each folder checkbox before the selection command can be sent."},
  {"s":"System folders, app data, dependencies and generated output stay excluded. Links are skipped.","c":"INFORMATIONAL","why":"Lists exclusions that apply in every folder mode."},
  {"s":"That search folder is no longer in the folder map.","c":"INFORMATIONAL","why":"A stale folder ID did not grant any folder access."},
  {"s":"A requested folder name does not identify one folder Rich can search in this company.","c":"INFORMATIONAL","why":"Rich's search tool reports why a named folder did not resolve within its current company grant. It performs no broader search."},
  {"s":"The search folder map is unavailable.","c":"INFORMATIONAL","why":"Reports that the host did not provide a folder inventory."},
  {"s":"The selected path reaches a different folder through a link.","c":"INFORMATIONAL","why":"Explains why this path did not grant search access."},
  {"s":"This folder is excluded from search.","c":"INFORMATIONAL","why":"Reports an eligibility refusal, including a folder that changed after the map was loaded."},
  {"s":"Tick a folder to start.","c":"ACTIONABLE","control":".rf-folder-row input[type=checkbox]:not([disabled])","fixture":"search-folders-off","why":"The folder checkboxes opt in to document search."},
  {"s":"Tick what to search.","c":"ACTIONABLE","control":".rf-folder-row input[type=checkbox]:not([disabled])","fixture":"search-folders-chosen","why":"The folder checkboxes change the chosen scope."},
  {"s":"What RichOS can search","c":"CONTROL","why":"Accessible label of the folder mode choices."},
  {"s":"indexing · word search works now","c":"FRAGMENT","why":"Follows the count of files still being indexed."},
  {"s":"searchable with RichFinder","c":"FRAGMENT","why":"Follows the count of files indexed by meaning."},
  {"s":"The relevance model returned no logits.","c":"NOT-RENDERED","why":"The relevance scorer keeps the existing result order if model output is invalid. The native diagnostic does not reach the window."},
  {"s":"Unexpected relevance scores.","c":"NOT-RENDERED","why":"The relevance scorer keeps the existing result order if model output is invalid. The native diagnostic does not reach the window."},
  {"s":"· quoted text required","c":"FRAGMENT","why":"Appended to the Documents heading's mode words when Require quoted text is checked."},
  {"s":"meaning · words","c":"INFORMATIONAL","why":"A document row's why-tag when it was found both by meaning and by its words (round 26: meaning, words, meaning · words, exact)."},
  {"s":"No documents match.","c":"ACTIONABLE","control":"#search-input","fixture":"search-empty","why":"No document matched. The field he retypes into is the affordance, and it is focused; the line under it says how to retry. Replaces `Nothing matches that.`."},
  {"s":"Try saying what it was about in other words.","c":"ACTIONABLE","control":"#search-input","fixture":"search-empty","why":"Under `No documents match.` with RichFinder in effect. The search field is the control."},
  {"s":"Text search needs one of your words in the file. Check RichFinder to search by what it is about.","c":"ACTIONABLE","control":"#srch-super","fixture":null,"why":"Under `No documents match.` with RichFinder unchecked. The checkbox it names is in the same view, above the list."},
  {"s":"The quote marks don’t match.","c":"ACTIONABLE","control":"#search-input","fixture":null,"why":"Require quoted text is checked and the query has an unpaired quote; nothing was relaxed on a guess (the PRD). He fixes the quote in the search field."},
  {"s":"No document contains","c":"FRAGMENT","why":"Opens `No document contains “…” word for word.` when Require quoted text finds no exact span. ACTIONABLE as a whole: the line under it names the #srch-strict checkbox."},
  {"s":"word for word.","c":"FRAGMENT","why":"Ends `No document contains “…” word for word.`."},
  {"s":"Uncheck Require quoted text to see related wording","c":"ACTIONABLE","control":"#srch-strict","fixture":null,"why":"Under `No document contains “…” word for word.`; the checkbox it names is in the same view."},
  {"s":"and documents about the same thing.","c":"FRAGMENT","why":"Ends `Uncheck Require quoted text to see related wording` when RichFinder is in effect."},
  {"s":"More documents could not be loaded.","c":"INFORMATIONAL","why":"The end of the Documents list when the next page could not be fetched (the host refused or failed). It replaces `Loading more…` so the list does not promise a page that is not coming; typing or toggling searches again."},
  {"s":"That document could not be opened.","c":"INFORMATIONAL","why":"Written on a document row when Open original fails without a reason of its own (the host's reasons, such as the file having changed since it was searched, are shown instead). The palette stays open; it says what happened."},
  {"s":"result-item srch-hit srch-nav","c":"NOT-RENDERED","why":"A class list main.js gives a company, thread or message row in the palette."},
  {"s":"transform .42s cubic-bezier(.22,.61,.36,1)","c":"NOT-RENDERED","why":"A CSS transition value main.js sets on a result row as it slides to its new place after a checkbox re-sorts the list (round 26)."},
  {"s":"the server answered {}","c":"NOT-RENDERED","why":"Rich's Pocket TTS voice download: `fetch_rich_voice_file`'s refusal for a non-success HTTP status (voice_provision.rs:602). Its only caller is `fetch_rich_voice`, whose only caller is the background thread in `fetch_rich_voice_in_background`; every error ends in `eprintln!` (:577 per attempt, :554 at the end) and none is returned to the webview. Until the files verify, Rich keeps speaking with `say`, so nothing is shown and nothing is asked."},
  {"s":"more than the pinned {} bytes arrived","c":"NOT-RENDERED","why":"The same Pocket TTS voice download: `fetch_rich_voice_file`'s refusal when a file outgrows its pinned size (voice_provision.rs:614). Same single background path, same `eprintln!` at :577 and :554, never returned to the webview."},
  {"s":"create the speech synthesis folder: {e}","c":"NOT-RENDERED","why":"The same Pocket TTS voice download: `fetch_rich_voice`'s refusal when the voice folder cannot be created (voice_provision.rs:574). Its only caller is the background thread in `fetch_rich_voice_in_background` (:554), which writes the error with `eprintln!` (:559) and returns nothing to the webview."},
  {"s":"textarea, [contenteditable=\"\"], [contenteditable=\"true\"], [contenteditable=\"plaintext-only\"], input:not([type]), input[type=\"text\"], input[type=\"search\"], input[type=\"url\"], input[type=\"tel\"], input[type=\"email\"], input[type=\"password\"], input[type=\"number\"]","c":"NOT-RENDERED","why":"A CSS selector list, not text anyone reads: `TYPED_INTO` in no-native-menu.js:18 (the right-click fix), two string literals joined by `+` and passed to `closest()` to decide which elements are text fields. Never drawn, never shown to a person."},
  // TERMINAL SETUP and YOUR NAME IN GIT (round 41, CEO 2026-10-25 "Build #14 and #15"): the two Settings rows, the
  // Terminal setup sheet, the Git name card and its sheets (ui/terminal-setup.js, ui/git-name.js, src-tauri git_name_host.rs).
  {"s":"), the way a new Terminal window starts.","c":"FRAGMENT","why":"The tail of the status line after the shell's name and path: \"From zsh (/bin/zsh), the way a new Terminal window starts.\" (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":", from your Git setup","c":"FRAGMENT","why":"The tail of the Your name in Git row's line after the user's own name: \"Dana Whitfield, from your Git setup\" (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":", listed below.","c":"FRAGMENT","why":"The tail of \"5 changes since 9:14 AM, listed below.\" (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":", when RichOS started","c":"FRAGMENT","why":"The tail of \"Read at 9:14 AM, when RichOS started\", the row's line and the sheet's status (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"<div class=\"tg-sheet\"><h2 class=\"tg-title\" id=\"ts-title\">Terminal setup</h2><p class=\"tg-lede\">Rich’s team works with the same tools and settings as your Terminal: what a new Terminal window gets from your shell setup (<span class=\"tg-path\">~/.zprofile</span>, <span class=\"tg-path\">~/.zshrc</span>). After you install a tool or change your shell setup, read it again here.</p><div class=\"tg-status\" id=\"ts-status\" role=\"status\" aria-live=\"polite\"><span class=\"tg-status-icon\" id=\"ts-icon\" data-contrast-role=\"indicator\"></span><div><div class=\"tg-status-main\" id=\"ts-main\"></div><div class=\"tg-status-sub\" id=\"ts-sub\"></div></div><button class=\"tg-btn tg-btn--gold\" type=\"button\" id=\"ts-read\">Read it again</button><span class=\"tg-status-bar\" aria-hidden=\"true\"></span></div><section class=\"tg-changes\" id=\"ts-changes\" aria-labelledby=\"ts-changes-title\" hidden><div class=\"tg-changes-head\"><h3 class=\"tg-changes-title\" id=\"ts-changes-title\"></h3><span class=\"tg-changes-when\" id=\"ts-changes-when\"></span></div><div id=\"ts-change-rows\"></div></section><div class=\"tg-found\"><section class=\"tg-found-col\" aria-labelledby=\"ts-folders-title\"><div class=\"tg-found-head\"><h3 class=\"tg-found-title\" id=\"ts-folders-title\">Folders it looks in for tools</h3><span class=\"tg-found-count\" id=\"ts-folders-count\"></span></div><p class=\"tg-found-why\">In this order, the first one that has a tool wins.</p><ol class=\"tg-list\" id=\"ts-folders\"></ol></section><section class=\"tg-found-col\" aria-labelledby=\"ts-settings-title\"><div class=\"tg-found-head\"><h3 class=\"tg-found-title\" id=\"ts-settings-title\">Settings it has</h3><span class=\"tg-found-count\" id=\"ts-settings-count\"></span></div><p class=\"tg-found-why\">Names only. Their values go to your team as they are and are never shown or kept.</p><div class=\"tg-chips\" id=\"ts-settings\"></div></section></div><div class=\"tg-foot\"><p class=\"tg-note\">Your team uses this from its next job. A job already running keeps the setup it started with.</p><button class=\"tg-btn\" type=\"button\" id=\"ts-done\">Done</button></div></div>","c":"FRAGMENT","why":"Markup of the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1), built as drawn from round 41; parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/terminal-and-git.js in both themes."},
  {"s":"Add an email. Git needs one with the name, like you@yourcompany.com.","c":"ACTIONABLE","control":"#git-name-save","fixture":null,"why":"An empty email refused, said beside the email field; typing clears it and Save tries again. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Change it in Settings","c":"CONTROL","why":"The link on the answered Git name card that opens Settings on the Your name in Git row (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"From your own Git setup,","c":"FRAGMENT","why":"The head of \"From your own Git setup, ~/.gitconfig\" in the read-only sheet, the file's path after it (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"Git puts this name and email on every change your team saves in your connected folders. Anyone who can see those folders, on GitHub for example, sees them.","c":"INFORMATIONAL","why":"Explanation on the Git name card or sheet (ui/git-name.js, round 41 piece 2); nothing to do beyond the controls it sits with. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"If you use GitHub, use your GitHub email so these changes show as yours.","c":"INFORMATIONAL","why":"Explanation on the Git name card or sheet (ui/git-name.js, round 41 piece 2); nothing to do beyond the controls it sits with. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"It is the same as at","c":"FRAGMENT","why":"The head of the Nothing changed line, a time after it (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"Kept in RichOS’s own settings. Your Terminal’s Git setup is not changed.","c":"INFORMATIONAL","why":"Explanation on the Git name card or sheet (ui/git-name.js, round 41 piece 2); nothing to do beyond the controls it sits with. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"New tool folder","c":"INFORMATIONAL","why":"A What changed row's word (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1)): it says what the read again found, never asks for anything."},
  {"s":"Not read yet: your shell didn’t finish when RichOS started","c":"ACTIONABLE","control":"#ts-read","fixture":null,"why":"The sheet's status when the start read never finished; Read it again is beside it. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Not read: your shell didn’t finish","c":"ACTIONABLE","control":"#set-terminal-open","fixture":null,"why":"The Terminal setup row's line when the start read never finished; the row opens the sheet where Read it again is. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Nothing changed: your team keeps the setup read at","c":"FRAGMENT","why":"The head of the Didn't finish line, the last good read's time after it (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"Open the file","c":"CONTROL","why":"The read-only sheet's link that opens the user's own Git setup file with the Mac's default app (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"Put your name on them in Settings","c":"CONTROL","why":"The link on the answered Git name card that opens Settings on the Your name in Git row (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"Read again at","c":"FRAGMENT","why":"The head of \"Read again at 9:52 AM\", a time after it (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"Read it again","c":"CONTROL","why":"The Terminal setup sheet's default button, #ts-read (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"Reading your Terminal setup…","c":"INFORMATIONAL","why":"The sheet's status while a read runs (at most 10 seconds); it ends by itself. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"RichOS could not find your Git setup file.","c":"ACTIONABLE","control":"#gn-open-file","fixture":null,"why":"git_name_host's refusal of Open the file / Show in Finder, said in the sheet's foot beside both links, which try again."},
  {"s":"RichOS could not open your Git setup file.","c":"ACTIONABLE","control":"#gn-open-file","fixture":null,"why":"git_name_host's refusal of Open the file / Show in Finder, said in the sheet's foot beside both links, which try again."},
  {"s":"RichOS couldn’t save this, so nothing changed and the save is still waiting. Try again.","c":"ACTIONABLE","control":"#git-name-save","fixture":null,"why":"A save that could not be written; the button beside it says Try again. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"RichOS won’t ask again.","c":"INFORMATIONAL","why":"Says what the answer did or that only the save waits (the Git name card or sheet (ui/git-name.js, round 41 piece 2)); nothing to do. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"RichOS, until you set yours","c":"ACTIONABLE","control":"#set-git-open","fixture":null,"why":"The Your name in Git row's line after Use RichOS; the row opens the sheet where a name is set. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Saved. Your team’s next saved change carries it.","c":"INFORMATIONAL","why":"Says what the answer did or that only the save waits (the Git name card or sheet (ui/git-name.js, round 41 piece 2)); nothing to do. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"That email isn’t complete. It needs an @ and a domain, like you@yourcompany.com.","c":"ACTIONABLE","control":"#git-name-save","fixture":null,"why":"A wrong email refused, said beside the email field; typing clears it and Save tries again. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"This Mac doesn’t have them set yet.","c":"INFORMATIONAL","why":"Explanation on the Git name card or sheet (ui/git-name.js, round 41 piece 2); nothing to do beyond the controls it sits with. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"This is the name your Terminal’s Git uses, so your team uses it too, as it is. To change it, change it there: your team’s next saved change uses the new one.","c":"INFORMATIONAL","why":"Explanation on the Git name card or sheet (ui/git-name.js, round 41 piece 2); nothing to do beyond the controls it sits with. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Tool folder gone","c":"INFORMATIONAL","why":"A What changed row's word (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1)): it says what the read again found, never asks for anything."},
  {"s":"Until it is read, your team has only the Mac’s basic tools, not the ones your Terminal has. Something in your shell setup may be waiting for input or for the network.","c":"ACTIONABLE","control":"#ts-read","fixture":null,"why":"Why an unread setup matters; Read it again is beside it. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Use “RichOS” instead","c":"CONTROL","why":"The Git name card's second answer, #git-name-skip (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"What name should go on your team’s saved work?","c":"ACTIONABLE","control":"#git-name-save","fixture":null,"why":"The Git name card's question, asked once; its fields and Save are on the card. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Your name in Git","c":"CONTROL","why":"The Settings row #set-git-open under Connected folders, and its sheet's title (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"Your shell didn’t finish within 10 seconds","c":"ACTIONABLE","control":"#ts-read","fixture":null,"why":"The sheet's status when a read again did not finish; the button beside it says Try again. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Your team is about to save its first change in","c":"FRAGMENT","why":"The head of the card's explanation, the connected folder's name after it in bold (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"Your team is about to save its first change in one of your folders. Git, which keeps the history of that folder, puts a name and an email on every change.","c":"ACTIONABLE","control":"#git-name-save","fixture":null,"why":"The card's explanation when the folder's name could not be told; Save is on the card. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Your team keeps working. Only this save waits for your answer.","c":"INFORMATIONAL","why":"Says what the answer did or that only the save waits (the Git name card or sheet (ui/git-name.js, round 41 piece 2)); nothing to do. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Your team’s changes carry the name RichOS","c":"INFORMATIONAL","why":"Says what the answer did or that only the save waits (the Git name card or sheet (ui/git-name.js, round 41 piece 2)); nothing to do. ui/tests/terminal-and-git.js renders it in both themes."},
  {"s":"Your team’s changes now carry","c":"FRAGMENT","why":"The head of the Saved line, the saved name and email after it (the Git name card or sheet (ui/git-name.js, round 41 piece 2))."},
  {"s":"its value is different now","c":"INFORMATIONAL","why":"A What changed row's word (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1)): it says what the read again found, never asks for anything."},
  {"s":"question-card ask tg-ask","c":"FRAGMENT","why":"CSS class names of the Git name card (ui/git-name.js), never rendered as text."},
  {"s":"the way a new Terminal window does. This takes a few seconds, never more than 10.","c":"FRAGMENT","why":"The tail of the Reading line after \"Starting zsh\" (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1))."},
  {"s":"tl-rich question-row tg-ask-row","c":"FRAGMENT","why":"CSS class names of the Git name card (ui/git-name.js), never rendered as text."},
  {"s":"Tool folders in a new order","c":"INFORMATIONAL","why":"A What changed row's word (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1)): it says what the read again found, never asks for anything. The same tool folders in a new order, review rv-20261025T011529Z-041708c7-5916 finding 2."},
  {"s":"now comes earlier, so a tool may come from it","c":"INFORMATIONAL","why":"The note after the folder that now comes first in a reordered PATH. A What changed row's word (the Terminal setup sheet (ui/terminal-setup.js, round 41 piece 1)): it says what the read again found, never asks for anything."},
  // A FILE RICH PUTS IN FRONT OF THE USER (round 36 screen 3, §138 item 12; `rich-files.js`, the
  // window's half `src-tauri/src/rich_files_host.rs`, the opener `opener.rs`, the phone route
  // `phone/routes.rs`). `tests/rich-files.js` renders the cards, the gone state and Ask Rich again,
  // and computes their contrast in both themes.
  {"s":"1 file from Rich","c":"FRAGMENT","why":"Round 36 screen 3: the accessible name of the cards' list (`.tl-rfiles`, role=list) when Rich attached one file. Read by a screen reader as the list's label; never drawn as text."},
  {"s":"files from Rich","c":"FRAGMENT","why":"Round 36 screen 3: the tail of the cards' list label for two or more files (\"2 files from Rich\"), joined to the count. Never drawn as text."},
  {"s":"Ask Rich again","c":"CONTROL","why":"Round 36 screen 3: the button on a file card whose file is gone (`.tl-rfile-ask`); it sends Rich \"Please send <name> again.\" through the composer's own send."},
  {"s":"No longer on this Mac. It was moved or deleted.","c":"ACTIONABLE","control":".tl-rfile[data-s=\"missing\"] .tl-rfile-ask","fixture":null,"why":"Round 36 screen 3: a file card's line when the file Rich attached has been moved or deleted (`rich-files.js` GONE, the opener's FILE_GONE, the phone route's 410 reason). He can act on it: Ask Rich again is the card's own button, shown in its place. `tests/rich-files.js` 'a file that is gone' renders both and presses it."},
  {"s":"Attached on this Mac (","c":"FRAGMENT","why":"Start of the recording attachment heading in the accepted Mac message. The recording count and the rest of the heading complete it."},
  {"s":", read where it is):","c":"FRAGMENT","why":"End of the recording attachment heading in the accepted Mac message. The recording count and its original reference are supplied separately."},
  {"s":"Files and recordings from Rich","c":"FRAGMENT","why":"Accessible name of the conversation list that contains recording cards. It names the list and is read by a screen reader."},
  {"s":"Please find the moments in","c":"FRAGMENT","why":"Start of the message generated by the recording card's Ask Rich again button. The recording name completes the request."},
  {"s":"Reopen this conversation to play the recording.","c":"ACTIONABLE","control":".tl-media .tl-media-reopen","fixture":null,"why":"The recording card offers its own reopen button when Output or the preview command has a different active conversation. The recovery case in tests/rich-files.js verifies the button opens the card's own conversation."},
  {"s":"The recording was moved, deleted or changed. Ask Rich to find the moments again.","c":"ACTIONABLE","control":".tl-media[data-s=\"missing\"] .tl-rfile-ask","fixture":null,"why":"The recording card shows the Ask Rich again button next to this message. The changed-recording case in tests/rich-files.js presses it."},
  {"s":"The recording changed. Ask Rich to find the moments again.","c":"ACTIONABLE","control":".tl-media[data-s=\"missing\"] .tl-rfile-ask","fixture":null,"why":"Output shows the version refusal and marks the corresponding recording card missing in the same conversation view. The card's Ask Rich again button starts recovery, as exercised by tests/rich-files.js."},
  {"s":"Open this moment on YouTube.","c":"UNREACHABLE","why":"The preview command rejects an online-only recording id. The webview sends its timestamp button to the YouTube opener and requests a preview only for a local recording."},
  {"s":"This moment can be played in RichOS.","c":"UNREACHABLE","why":"The YouTube command refuses a recording with no YouTube address. The webview routes a local recording to the Output player."},
  {"s":"That moment is no longer here.","c":"INFORMATIONAL","why":"The YouTube opener refused a stale point index. The card reports that the old timestamp is unavailable."},
  {"s":"This Mac could not open the moment on YouTube.","c":"INFORMATIONAL","why":"The card reports that the system could not open the requested URL. The timestamp button remains available for another try."},
  {"s":"This conversation does not have those moments.","c":"INFORMATIONAL","why":"The opener or preview reports that the active conversation does not contain the requested recording. It does not disclose another conversation's data."},
  {"s":"I don't have that file in this conversation.","c":"INFORMATIONAL","why":"Round 36 screen 3: `opener.rs` NOT_ATTACHED, when a card's id is not in the conversation's record (the conversation changed under the click). Shown in the card's line by `rich-files.js`. It states what the shell has; the cards on screen are the ones that open."},
  {"s":"This file was replaced by a link or a folder, so I won't open it from here.","c":"INFORMATIONAL","why":"Round 36 screen 3: `opener.rs` FILE_REFUSED, shown in a card's line when its file was swapped for a link or a folder after Rich attached it. It says why nothing opened and asks nothing: the file the card pointed at is no longer there to open."},
  {"s":"This file is too large to send to your phone. Open it on your Mac.","c":"NOT-RENDERED","why":"Round 36 screen 3, the phone route (`phone/routes.rs` rich_file, 413): the reason the PHONE shows on a file over 100 MB, in its own app. It never reaches this window's DOM."},
  {"s":"Missing file scope","c":"NOT-RENDERED","why":"`--files-mcp` with no scope path (main.rs): the file tool server's own startup refusal, written to its stderr for the parent lease. Never reaches the webview."},
  {"s":"File tool server: {error}","c":"NOT-RENDERED","why":"The file tool server's failure line (main.rs `--files-mcp`), written to its stderr for the parent lease, as the question tool server's is. Never reaches the webview."},
  {"s":"Browser tool server: {error}","c":"NOT-RENDERED","why":"The browser reader's server failure line (main.rs `--browser-mcp`, the team's richos_browser tools), written to its stderr for the parent lease, as the LinkedIn tool server's is. Never reaches the webview."},
  {"s":"LinkedIn tool server: {error}","c":"NOT-RENDERED","why":"The LinkedIn tool server's failure line (main.rs `--linkedin-mcp`, Rich's read_profile), written to its stderr for the parent lease, as the file tool server's is. Never reaches the webview."},
  {"s":"reading the browser needs macOS Accessibility","c":"NOT-RENDERED","why":"The `--linkedin-mcp` arm's error on a build that is not macOS (main.rs), printed after `LinkedIn tool server:` on its stderr. RichOS ships for macOS only; never reaches the webview."},
  {"s":"open exited with {status}","c":"NOT-RENDERED","why":"linkedin_host.rs: why `/usr/bin/open` did not open a LinkedIn page, the tail of the tool error Rich's read_profile returns to the model ('<browser> could not be asked to open <address>: …'). Rich says it in his own words; it never reaches the webview as a string."},
  {"s":"file {n} of {total}: {last}","c":"NOT-RENDERED","why":"The same Pocket TTS voice download: `fetch_rich_voice`'s refusal after a file's last attempt failed (voice_provision.rs:595). Same single background path, same `eprintln!` at :559, never returned to the webview."},
  // The instructions update (CEO, 2026-10-22; built as drawn from richos-hq round 37): the question, the update and the before and after (ui/instructions-update.js), and the shell's refusals behind them (main.rs).
  {"s": "\" type=\"button\" role=\"tab\" data-k=\"", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "\"/><path fill=\"var(--gold)\" d=\"", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "</div><p class=\"iu-q-text\" id=\"iu-q-text\">You previously modified Rich’s instructions (<code>rich.md</code> and/or <code>stu.md</code>), but the new RichOS version has improved/updated instructions now. OK to update your modified instructions too?</p><ul class=\"iu-files\" id=\"iu-q-files\" aria-label=\"Your modified files\"></ul><p class=\"iu-q-error\" id=\"iu-q-error\" hidden></p><div class=\"iu-q-actions\"><button class=\"desk-btn\" type=\"button\" id=\"iu-no\">No</button><button class=\"desk-btn desk-btn--confirm\" type=\"button\" id=\"iu-ok\">OK</button></div></div><div class=\"iu-q-work\" role=\"status\" aria-live=\"polite\"><div class=\"iu-q-work-head\">", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<button type=\"button\" class=\"", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<div class=\"iu-cell iu-after", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<div class=\"iu-cell iu-before", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<div class=\"overlay iu-overlay\" id=\"instructions-update-result\" hidden role=\"dialog\" aria-labelledby=\"iu-r-title\" data-dismiss=\"control:#iu-done\"><div class=\"overlay-panel iu-sheet\"><div class=\"iu-head\"><div class=\"iu-head-row\"><h2 class=\"iu-title\" id=\"iu-r-title\">Before and after</h2><span class=\"iu-done-chip\">", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<h2 id=\"iu-work-title\">Updating your instructions…</h2></div><p class=\"iu-q-lede\">Keeping everything from the RichOS update and editing out your instructions that conflict with it.</p><div class=\"iu-q-progress\" aria-hidden=\"true\"><i></i></div><ul class=\"iu-files\" id=\"iu-w-files\"></ul><p class=\"iu-q-error\" id=\"iu-w-error\" hidden></p><div class=\"iu-q-actions\" id=\"iu-w-actions\" hidden><button class=\"desk-btn desk-btn--confirm\" type=\"button\" id=\"iu-w-close\">Close</button></div></div></div></div>", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<span>Updated</span></span><div class=\"iu-tabs\" role=\"tablist\" aria-label=\"Your updated files\"></div></div><p class=\"iu-lede\">Everything from the RichOS update is in. Your instructions that conflicted with it are edited out.</p><div class=\"iu-fileline\"><span>Your file,</span><code id=\"iu-path\"></code><button class=\"iu-link\" type=\"button\" id=\"iu-open\">Open the file</button><button class=\"iu-link\" type=\"button\" id=\"iu-reveal\">Show in Finder</button><span class=\"iu-legend\"><span><span class=\"iu-key iu-key--add\" aria-hidden=\"true\">+</span>Added from the RichOS update</span><span><span class=\"iu-key iu-key--del\" aria-hidden=\"true\">−</span>Edited out</span></span></div></div><div class=\"iu-well\"><div class=\"iu-scroll\" tabindex=\"0\" aria-label=\"Before and after, side by side\"><div class=\"iu-cols-head\" aria-hidden=\"true\"><div>Before <small>your file as it was</small></div><div>After <small>your file now</small></div></div><div class=\"iu-rows\"></div></div><div class=\"iu-map\" aria-label=\"Where the edits are\"></div></div><div class=\"iu-foot\"><div class=\"iu-nav\"><button class=\"iu-nav-btn\" type=\"button\" id=\"iu-prev\" aria-label=\"Previous edit\">", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "<svg viewBox=\"0 0 744 744\" aria-hidden=\"true\"><path fill=\"var(--ink)\" d=\"", "c": "FRAGMENT", "why": "Markup of the instructions update (ui/instructions-update.js: the question, the update and the before and after, built as drawn from round 37); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/instructions-update.js in both themes."},
  {"s": "Updating your instructions…", "c": "INFORMATIONAL", "why": "The update's heading while Rich rewrites the user's changed rich.md/stu.md, one file after another; nothing to do but wait, and each file says Updating, Next or Done."},
  {"s": "Your instructions are updated", "c": "INFORMATIONAL", "why": "The same heading once every file is done; the before and after opens by itself a moment later."},
  {"s": "Your instructions could not all be updated", "c": "INFORMATIONAL", "why": "The heading when a file's update was refused; the refusal's own sentence is under it and Close is beside it. A file already updated stays updated and the other is asked about again at the next start."},
  {"s": "px round 12px", "c": "NOT-RENDERED", "why": "A CSS clip-path value the before and after grows from (instructions-update.js); never text in the DOM."},
  {"s": "the engine is unavailable", "c": "FRAGMENT", "why": "Follows 'That could not be done:' on the instructions question or update (main.rs decline_instructions_update/update_instructions_file); the sheet keeps No and OK, or Close, beside it."},
  {"s": "there is no home folder", "c": "FRAGMENT", "why": "Follows 'That could not be done:' on the instructions question or update (main.rs); the sheet keeps No and OK, or Close, beside it."},
  {"s": "{name} could not be opened ({status})", "c": "FRAGMENT", "why": "Follows 'That could not be done:' in the before and after's edit line when Open the file or Show in Finder fails (main.rs instructions_file_open); both controls stay beside it to try again."},
  {"s": "{name} could not be opened: {e}", "c": "FRAGMENT", "why": "Follows 'That could not be done:' in the before and after's edit line when Open the file or Show in Finder fails (main.rs instructions_file_open); both controls stay beside it to try again."},
  {"s": "{name} is not one of the instruction files", "c": "NOT-RENDERED", "why": "instructions_file_open refuses any name but rich.md and stu.md; the screen only ever asks for those two, so this never reaches the user."},
  {"s":"<span class=\"acc-pill is-resting\"><i></i>Sign-in not confirmed</span>","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"Refresh shows the latest saved reading.","c":"INFORMATIONAL","why":"Describes the Refresh button beside the reading."},
  {"s":"Close this panel, choose Claude accounts and sign in, then refresh.","c":"ACTIONABLE","control":"#quota-close","fixture":"quota-signed-out","why":"The Technical view names the actual sign-in route. Its own Close control returns to Settings, where Claude accounts opens sign-in."},
  {"s":"No usage reading yet.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"Not signed in on this Mac.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"RichOS has not confirmed whether this account is signed in.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"Signed in; no usage reading.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"This account is not signed in on this Mac.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"This account is signed in on this Mac.","c":"INFORMATIONAL","why":"Authentication and usage readings are separate facts. This line states only what the last check established, without asserting an unknown account is signed out or lacks limits."},
  {"s":"Claude Code did not answer just now.","c":"ACTIONABLE","control":"#quota-refresh","fixture":null,"why":"The usage-reader verdict is rendered by the Technical quota view. quota.js tests cover the refresh control beside failed and absent readings. The account card independently presents the sign-in verdict."},
  {"s":"Claude Code did not report subscription limits for this account.","c":"ACTIONABLE","control":"#quota-refresh","fixture":null,"why":"The usage-reader verdict is rendered by the Technical quota view. quota.js tests cover the refresh control beside failed and absent readings. The account card independently presents the sign-in verdict."},
  {"s":"Claude Code returned quota data this version of RichOS could not read.","c":"ACTIONABLE","control":"#quota-refresh","fixture":null,"why":"The usage-reader verdict is rendered by the Technical quota view. quota.js tests cover the refresh control beside failed and absent readings. The account card independently presents the sign-in verdict."},
  {"s": "This Claude account is not signed in on this Mac.", "c": "ACTIONABLE", "control": "#quota-close", "fixture": "quota-signed-out", "why": "The Technical quota view explains the sign-out and names the route through its own Close control to Claude accounts. The signed-out fixture verifies that Close is present beside the verdict."},
  // Your instructions (round 36 screen 1, CEO 2026-10-21; with his two ⓘ, docs/ceo-input/2026-10-21_1): the Settings row's line, the sheet, its tooltips and Rich's Saved card (ui/your-instructions.js), and Have Rich ask me (main.js).
  {"s":"\" type=\"button\" aria-label=\"","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":", followed in every company","c":"FRAGMENT","why":"The tail of the Settings row's line, after its count: \"6 rules, followed in every company\" (your-instructions.js rowLine). Never alone."},
  {"s":"-tip\" role=\"tooltip\" hidden>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"-wrap\"><button class=\"cx-info\" id=\"","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"</button><div class=\"cx-tip yi-tip","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"</div><div class=\"yi-editor-wrap\"><textarea class=\"yi-editor\" id=\"yi-editor\" spellcheck=\"true\" aria-label=\"Your instructions\" aria-describedby=\"yi-lede\"></textarea><div class=\"yi-glow\" aria-hidden=\"true\"></div></div><div class=\"yi-ask\"><p>Not sure what to write? Rich can ask you a few questions and write them down for you.</p><button class=\"desk-btn desk-btn--confirm\" type=\"button\" id=\"yi-ask-rich\">Have Rich ask me</button></div><div class=\"yi-file\"><span class=\"yi-file-place\">Kept in your own file, <code id=\"yi-path\"></code>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"</span><button class=\"yi-link\" type=\"button\" id=\"yi-open\">Open the file</button><button class=\"yi-link\" type=\"button\" id=\"yi-reveal\">Show in Finder</button></div><div class=\"yi-foot\"><span class=\"yi-save\" id=\"yi-save\" role=\"status\" aria-live=\"polite\"></span><button class=\"yi-link\" type=\"button\" id=\"yi-close\" hidden>Close</button><button class=\"desk-btn desk-btn--confirm\" type=\"button\" id=\"yi-done\">Done</button></div></div></div>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"<p class=\"cx-p yi-tip-head\">Info for technical people</p><ul class=\"yi-tip-list\"><li>At the start of each Rich or Stu session, the RichOS app makes a fresh copy of your <code>rich.md</code> and <code>stu.md</code> for that session. (Stu is Rich’s twin brother who works behind the scenes as the orchestrator of your AI team. Rich talks to you and makes sure the work gets done to spec.)</li><li><code>rich.md</code> and <code>stu.md</code> each work like a <code>CLAUDE.md</code> or <code>AGENTS.md</code> for one agent. Each file is that agent’s own standing instructions.</li><li><code>instructions.md</code> contains your shared extra rules for both. You write a rule once and Rich and Stu both follow it from their next session. So, <code>rich.md</code> and <code>stu.md</code> contain rules that are different for each at the top. And the contents of <code>instructions.md</code> are added to each of those files at the bottom under the heading “The user’s own instructions”.</li></ul>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"<p class=\"cx-p\">“Every time” is an ambition because it cannot be guaranteed. That has to do with fundamental limitations of modern-day AI.</p><p class=\"cx-p\">So, in practice, <strong>you have to expect that sometimes one of those rules will be ignored</strong>.</p><p class=\"cx-p\">RichOS is constantly developing new ways and updating the app to prevent that from happening as much as technically possible.</p>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"<span class=\"cx-info-wrap yi-info-wrap\" id=\"","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"About “every time”","c":"CONTROL","why":"The accessible name of the ⓘ after the asterisk under the sheet's first line (#yi-every)."},
  {"s":"Ask me how I want you to work and write my answers down as my instructions.","c":"CONTROL","why":"The words #yi-ask-rich (Have Rich ask me) sends to Rich in the Onboarding conversation, as a PRESSED button through send(): never shown as the user's bubble (Turn::pressed). Like the first-run Start the questions payload, an affordance's effect spelled out, not a state."},
  {"s":"Every company</span></div><p class=\"yi-lede\" id=\"yi-lede\">Rich follows these <b>in full, every time*, in every company</b>: when he talks with you and when he directs your team. Write them in your own words. There is no length limit.</p><div class=\"yi-note\">*","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"For example: - Ask me before spending more than $500. - Show me any email to a customer before it goes out. - Start every report with the answer.","c":"INFORMATIONAL","why":"The example hint (placeholder) of the empty instructions editor, round 36's three example lines. It disappears the moment the user writes."},
  {"s":"Have Rich ask me","c":"CONTROL","why":"The label of #yi-ask-rich on a new user's instructions sheet, and the pressed label main.js sends its words under."},
  {"s":"Info for technical people","c":"CONTROL","why":"The accessible name of the ⓘ after the file's place on the sheet (#yi-tech); the same words head its tooltip, the CEO's (docs/ceo-input/2026-10-21_1)."},
  {"s":"Not written yet","c":"ACTIONABLE","control":"#set-instructions-open","fixture":null,"why":"The Settings row's line for an empty instructions file; it sits inside the row that opens the sheet where they are written. ui/tests/your-instructions.js renders it on a new user's empty file."},
  {"s":"Nothing written yet.","c":"ACTIONABLE","control":"#yi-editor","fixture":null,"why":"The sheet's saved line while the user's instructions file is empty; the editor it sits under is where they write, and Have Rich ask me is beside it. ui/tests/your-instructions.js renders it on a new user's empty file."},
  {"s":"Saved. Rich follows the change from your next new conversation.","c":"INFORMATIONAL","why":"The sheet's saved line once the user's instructions are on disk (your_instructions_save). Nothing to do; it says when Rich follows the change: from the user's next new conversation, the CEO's OK of 2026-10-21 12:17:30Z."},
  {"s":"Saved</span></div><ul class=\"yi-card-rules\" aria-label=\"Your instructions, as saved\"></ul><div class=\"yi-card-foot\"><p>Followed in every company.</p><button class=\"desk-btn yi-card-open\" type=\"button\">See your instructions</button></div></div>","c":"FRAGMENT","why":"Markup of the user's instructions sheet, its two ⓘ and Rich's Saved card (ui/your-instructions.js, built as drawn from round 36 screen 1 with the CEO's ⓘ of docs/ceo-input/2026-10-21_1); parsed as markup, never rendered as one sentence. Its words and controls are exercised by ui/tests/your-instructions.js in both themes."},
  {"s":"The file changed elsewhere. Review both edits. Press Done to save them.","c":"ACTIONABLE","control":"#yi-done","fixture":null,"why":"The instructions sheet keeps both edits in its text box. Done saves the reviewed draft (your-instructions.js)."},
  {"s":"That could not be saved:","c":"FRAGMENT","why":"The prefix of a refused save on the instructions sheet, with the shell's own reason appended (your_instructions::save). The editor stays as typed, so the next keystroke tries again."},
  // ---- The live Mac resources square (round 47, the CEO's pick: Ink, Readout by right-click; `resources.js`) ----
  {"s": "<div class=\"res-card-head\"><span class=\"res-card-title\">This Mac</span><span class=\"res-chip\" data-k=\"chip\"></span></div><div class=\"res-graph-wrap\"><canvas class=\"res-graph\" aria-hidden=\"true\"></canvas></div><div class=\"res-axis\" aria-hidden=\"true\"><span>60 seconds ago</span><span>Now</span></div><dl class=\"res-rows\" data-k=\"rows\"></dl><p class=\"res-note\" data-k=\"note\" hidden></p><p class=\"res-view-hint\"></p><div class=\"res-foot\"><span data-k=\"age\"></span><span>Agents read this too</span></div>", "c": "FRAGMENT", "why": "Markup of the Mac resources card (round 47, ui/resources.js), assigned to innerHTML and never shown as one string. Its words are classified one by one, and ui/tests/resources.js walks the rendered card in every state and both themes."},
  {"s": "<dt class=\"res-lead\">CPU</dt><dd></dd><dt><i class=\"res-sw u\"></i>User</dt><dd></dd><dt><i class=\"res-sw s\"></i>System</dt><dd></dd><span class=\"res-gap\"></span><dt class=\"res-lead\"><i class=\"res-sw m\"></i>RAM</dt><dd></dd><div class=\"res-membar\" aria-hidden=\"true\"><i class=\"\" style=\"width:%\"></i></div><dt>Compressed</dt><dd></dd><dt>Memory pressure</dt><dd></dd><dt>Swap used</dt><dd></dd>", "c": "FRAGMENT", "why": "Markup of the Mac resources card (round 47, ui/resources.js), assigned to innerHTML and never shown as one string. Its words are classified one by one, and ui/tests/resources.js walks the rendered card in every state and both themes."},
  {"s": "<dt class=\"res-lead\">CPU</dt><dd>Measuring…</dd><dt class=\"res-lead\">RAM</dt><dd>Measuring…</dd>", "c": "FRAGMENT", "why": "Markup of the Mac resources card (round 47, ui/resources.js), assigned to innerHTML and never shown as one string. Its words are classified one by one, and ui/tests/resources.js walks the rendered card in every state and both themes."},
  {"s": "First reading in a second", "c": "INFORMATIONAL", "why": "The card's age line while the sampler finishes its first one-second interval (round 47, Measuring). Nothing to do; the reading arrives on its own."},
  {"s": "Last reading ago", "c": "FRAGMENT", "why": "Composed as \"Last reading N seconds ago\" in the card's age line when the history is held (Not current, Unavailable). INFORMATIONAL as a whole."},
  {"s": "Mac resources view", "c": "CONTROL", "why": "The accessible name of the square's right-click menu (#res-menu), whose two choices are Ink and Readout (round 47, the CEO's pick)."},
  {"s": "No reading yet", "c": "INFORMATIONAL", "why": "The card's age line when the sampler has never supplied a reading to this window. A fact, with the status beside it saying Unavailable or Measuring."},
  {"s": "RichOS can't read this Mac's counters right now. The last minute is kept, grayed out.", "c": "INFORMATIONAL", "why": "Round 47's Unavailable sentence: the native sampler cannot read the counters. There is nothing the user can change in the app; the square says so instead of showing 0%."},
  {"s": "Taking the first reading. Nothing is shown until there is one.", "c": "INFORMATIONAL", "why": "Round 47's Measuring sentence, while no one-second interval exists yet. It ends by itself within a second or two."},
  {"s": "The Mac slept for a while. The gap is that time; nothing was measured.", "c": "INFORMATIONAL", "why": "Round 47's after-sleep sentence under the card's graph, explaining the hatched gap labeled Asleep. Nothing to do."},
  {"s": "The reading stopped. The graph is held where it was. Nothing here is current.", "c": "INFORMATIONAL", "why": "Round 47's Not current sentence (no sample for over three seconds). It says what the grayed graph is; nothing for the user to do."},
  {"s": "Updated just now", "c": "INFORMATIONAL", "why": "The card's age line while the reading is live."},
  {s: "Press ↓ to choose Ink or Readout", c: "ACTIONABLE", control: "#res-square", fixture: "resources-keyboard", why: "The focused resources square exposes the view menu with Down Arrow. The hint and its visible enabled keyboard control are checked together; the resource suite exercises selection and persistence."},

  // RichFiles information page, standalone launch, Output actions and the RichFinder macOS Service.
  {s: "Your files, with their full names and the keys you already know", c: "INFORMATIONAL", why: "The RichFiles page introduces the file browser."},
  {s: "RichFiles is a file browser for your Mac. Its List view shows every file's whole name and extension and its keys work the way they do on Windows: Ctrl+C copies, Ctrl+V pastes, F2 renames, Enter opens.", c: "INFORMATIONAL", why: "The page describes List view and the Windows shortcuts."},
  {s: "It is its own app, with its own icon in the Dock.", c: "INFORMATIONAL", why: "The page describes how the standalone app appears in the Dock."},
  {s: "It opens in its own window, next to RichOS.", c: "INFORMATIONAL", why: "The page explains where the standalone app opens."},
  {s: "Opens in its own window · free · open-source", c: "INFORMATIONAL", why: "The caption beside the launch button summarizes the app."},
  {s: "Always open RichFiles in its own window", c: "CONTROL", why: "Label shared by the launch preference switches on the page and in Settings."},
  {s: "On. From now on, the RichFiles icon opens RichFiles in its own window. You will not see this page again. To get it back, turn this off in Settings.", c: "ACTIONABLE", control: "#rf-always", fixture: null, why: "The page explains the active preference next to its switch. Settings also has the switch."},
  {s: "Turn this on and the RichFiles icon on the left stops showing this page. From then on, every click on it opens RichFiles right away, as its own app.", c: "ACTIONABLE", control: "#rf-always", fixture: null, why: "The page explains what the adjacent switch enables."},
  {s: "On: the RichFiles icon opens RichFiles as its own app.", c: "ACTIONABLE", control: "#set-richfiles-always", fixture: null, why: "The Settings row describes the enabled state of its own switch."},
  {s: "Off: the RichFiles icon opens the RichFiles page.", c: "ACTIONABLE", control: "#set-richfiles-always", fixture: null, why: "The Settings row describes the disabled state of its own switch."},
  {s: "Full names, always", c: "INFORMATIONAL", why: "Heading for a fact about the RichFiles List view."},
  {s: "List view shows the whole file name and its extension. Nothing is cut short.", c: "INFORMATIONAL", why: "The fact card explains how List view displays filenames."},
  {s: "The keys you already know", c: "INFORMATIONAL", why: "Heading for the fact about familiar file shortcuts."},
  {s: "Copy, paste, rename and open with the keys you use on Windows or switch to the Mac's own.", c: "ACTIONABLE", control: "[data-rf-setting='windowsKeys']", fixture: null, why: "The same page offers the Windows keys switch described by the fact card."},
  {s: "Tabs, panes and workspaces", c: "INFORMATIONAL", why: "Heading for the fact about RichFiles folder layouts."},
  {s: "Keep several folders open side by side and come back to the same layout later.", c: "INFORMATIONAL", why: "Describes the file manager's workspace feature."},
  {s: "Use RichFiles for folders", c: "CONTROL", why: "Label for the switch that changes the Mac's folder association."},
  {s: "A folder opened from another app opens in RichFiles, not in Finder.", c: "INFORMATIONAL", why: "Explains the adjacent folder association switch."},
  {s: "Open pictures in RichGlance", c: "CONTROL", why: "Label for the switch that changes the picture viewer."},
  {s: "Double-clicking a picture opens it in RichGlance, the viewer that comes with RichFiles.", c: "INFORMATIONAL", why: "Explains what the picture viewer switch changes."},
  {s: "Ctrl+C copies, F2 renames, Enter opens. Off uses the Mac's own keys.", c: "INFORMATIONAL", why: "Explains the keyboard convention used when the switch is on or off."},
  {s: "RichFiles could not open.", c: "INFORMATIONAL", why: "The bridge reports that macOS could not launch the bundled app."},
  {s: "RichFiles settings are unavailable.", c: "INFORMATIONAL", why: "The bridge reports that the native settings service did not complete."},
  {s: "That RichFiles setting is unavailable.", c: "INFORMATIONAL", why: "The bridge rejects a request for an unknown setting."},
  {s: "This installation has an incompatible Git view.", c: "INFORMATIONAL", why: "Output reports that the bundled native Git renderer cannot open."},
  {s: "Invalid RichFiles bundle path.", c: "INFORMATIONAL", why: "The rail reports an invalid installation path when the native browser cannot load."},
  {s: "No search text was provided", c: "NOT-RENDERED", why: "The native RichFinder Service returns this to macOS for a missing pasteboard."},
  {s: "Open RichFinder in the main RichOS window", c: "NOT-RENDERED", why: "The quiet Service query command rejects a call from another window. The web shell never displays its error."},
  {s: "RichFiles could not load from this installation.", c: "INFORMATIONAL", why: "The rail reports a failure to load the bundled browser library."},
  {s: "RichFiles could not reach the window.", c: "INFORMATIONAL", why: "The rail reports that macOS could not deliver a request to its window."},
  {s: "RichFiles requires macOS.", c: "INFORMATIONAL", why: "The desktop bridge reports the platform requirement when it cannot perform the command."},
  {s: "RichFinder is unavailable", c: "NOT-RENDERED", why: "The native Service returns this to macOS. The shell's Service-query invocation handles it quietly."},
  {s: "Show in RichFiles", c: "CONTROL", why: "The Output menu action reveals the file in standalone RichFiles. The Output suite exercises the action."},
  {s: "The output has no filename.", c: "INFORMATIONAL", why: "The Output action reports an invalid file reference before asking the browser to reveal it."},
  {s: "The search text is too long", c: "NOT-RENDERED", why: "The native Service returns this to macOS when the selected text exceeds its query limit."},
  {s: "The search text is unavailable", c: "NOT-RENDERED", why: "The native Service returns this to macOS when it cannot read the selected text."},
  {s: "The search text type is unavailable", c: "NOT-RENDERED", why: "The native Service returns this to macOS when it cannot resolve the pasteboard type."},
  {s: "This build does not contain RichFiles.", c: "INFORMATIONAL", why: "The desktop bridge reports that the native browser is absent from this installation."},

  // ROUND 145 (richos-hq design/mockups/rounds/round-145): RichCleaner from the click on the rail. Its setup and
  // settings are a sheet in its own window (cleaner.js), its state beside its name, one row under the title bar.
  // tests/cleaner.js drives each of these in the real renderer; the setup's gold button is always the next thing.
  {"s": "<b> things left</b> before you start.", "c": "ACTIONABLE", "control": ".cs-foot .cs-btn.is-gold", "fixture": null, "why": "Round 145 setup sheet's foot, composed with the count (Two, Three, Four): beside it the one gold button does the next missing thing (Turn on RichScribe, Allow microphone, Open System Settings, Choose a folder)."},
  {"s": "<b>One thing left</b> before you start.", "c": "ACTIONABLE", "control": ".cs-foot .cs-btn.is-gold", "fixture": null, "why": "Round 145 setup sheet's foot with one thing missing: the gold button beside it does that thing."},
  {"s": "<b>Everything is ready.</b>", "c": "INFORMATIONAL", "why": "Round 145 setup sheet's foot when nothing is missing; the gold Turn on RichCleaner button beside it is the only thing left, and the line asks nothing."},
  {"s": "RichScribe is still getting ready. You can turn on now.", "c": "INFORMATIONAL", "why": "Round 145 rule 7: the setup foot while RichScribe's one-time voice download runs. Nothing waits on it; Turn on RichCleaner stays offered beside it."},
  {"s": "<button type=\"button\" class=\"cs-back\" data-action=\"back\">All files</button><div class=\"rf-det-top\"><span class=\"rf-det-thumb\"></span><div><h2 class=\"rf-det-name\"></h2><div class=\"rf-det-kind\"> bytes</div></div></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js paintDetails): the details' head with round 145's All files button, which only a narrow window shows. Parsed as markup, never shown as this literal."},
  {"s": "<div class=\"cs-keys\" role=\"group\" aria-label=\"Choose your key\"><p>Changing it here changes it in RichScribe too.</p></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js sheetHtml): round 145's key chooser, F1 to F19, the current key gold. Parsed as markup; its line says the key is RichScribe's too."},
  {"s": "<div class=\"cs-sheet\" role=\"dialog\" aria-labelledby=\"cs-title\" tabindex=\"-1\"> <div class=\"cs-body\"> <div class=\"dict-card\"><span class=\"dict-spine\"></span><div class=\"dict-card-main\"><h3 class=\"dict-card-title\"></h3><p class=\"dict-card-sub\"></p></div><button class=\"dict-switch\" type=\"button\" role=\"switch\" data-action=\"toggle\" aria-checked=\"\" aria-label=\"RichCleaner\"></button></div> <section class=\"cs-group\"><h3>How you use it</h3><ul class=\"cs-rows\"></ul></section> <section class=\"cs-group\" data-row=\"needs\"><h3>What RichCleaner needs</h3><ul class=\"cs-rows\"></ul></section> <section class=\"cs-group\" data-row=\"folder\"><h3>Where files go</h3><ul class=\"cs-rows\"></ul></section> <div class=\"cs-notes\"> <p class=\"cs-note\"><b>What leaves this Mac.</b> The file's name, your note and your folder names go to your RichOS model connection, to choose a folder. The file itself never leaves. RichScribe turns your voice into words on this Mac.</p> <p class=\"cs-note\"><b>Only while RichOS is running.</b> Quitting RichOS stops RichCleaner. Filed files stay in their folders.</p> <p class=\"cs-note\"><b>Without the key.</b> In Finder, choose Services, then Add spoken note with RichCleaner.</p> </div> </div> <footer class=\"cs-foot\"><p>Changes are saved as you make them.</p></footer></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js sheetHtml): round 145's settings sheet. Parsed as markup, never shown as this literal; its switch, key, Clear my Desktop right away, the rows and Done are driven by tests/cleaner.js."},
  {"s": "<div class=\"cs-sheet\" role=\"dialog\" aria-labelledby=\"cs-title\" tabindex=\"-1\"> <div class=\"cs-body\"> <section class=\"cs-group\" data-row=\"needs\"><h3>Before you start</h3><ul class=\"cs-rows\"></ul></section> <p class=\"cs-note\">Works while RichOS is running. The file stays on this Mac; its name and your note go to your RichOS model connection to choose a folder.</p></div> <footer class=\"cs-foot\"><p></p></footer></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js sheetHtml): round 145's setup sheet. Parsed as markup; its gold button is always the next thing to do."},
  {"s": "<div class=\"rf-empty cs-empty\"><h3>A clear Desktop starts here</h3><p>Then find them here by their name or by what you said.</p></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js emptyState): on and nothing filed yet, with the three steps drawn and the user's key. Parsed as markup."},
  {"s": "<div class=\"rf-empty cs-empty\"><img src=\"\" alt=\"\"><h3>RichCleaner is off</h3><p>Turn it on to file the Desktop files you describe. Your files stay where they are until you do.</p></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js emptyState, off and empty). Parsed as markup; its button hole is the gold Turn on RichCleaner, which turns it on in the window."},
  {"s": "<div class=\"rf-empty cs-empty\"><img src=\"\" alt=\"\"><h3>RichCleaner isn't set up yet</h3><p>It takes a minute. Then select a file on your Desktop (or multiple files), say what it is and RichCleaner will take care of it.</p></div>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js emptyState, setup closed without turning on). Parsed as markup; its button hole is the gold Set up RichCleaner, which opens the setup sheet."},
  {"s": "<div class=\"rf-empty\"><img src=\"assets/app-icons/richcleaner-128.png\" alt=\"\"><h3>No matching files</h3><p>Try a different filename or words from your note.</p></div>", "c": "NOT-RENDERED", "why": "An HTML skeleton caught by the lexical scanner (cleaner.js paintList): a search that finds nothing, in the app's own words. Parsed as markup; the search field above it is where a different word goes."},
  {"s": "<li class=\"cs-row no-mark is-switch\"><span class=\"cs-txt\"><span class=\"cs-t\">Clear my Desktop right away</span><span class=\"cs-s\">Files go to the Inbox folder at once, then into their own folder a moment later.</span></span><span class=\"cs-ctl\"><button type=\"button\" class=\"cs-switch\" role=\"switch\" aria-checked=\"\" data-action=\"inbox\" aria-label=\"Clear my Desktop right away\"></button></span></li>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js sheetHtml): the settings row with its own switch. Parsed as markup."},
  {"s": "<li class=\"cs-row no-mark\"><span class=\"cs-txt\"><span class=\"cs-t\">Your key</span><span class=\"cs-s\"> starts and finishes. RichScribe uses the same key.</span></span><span class=\"cs-ctl\"></span></li>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js sheetHtml): the key row, its key drawn as a key and Change beside it. Parsed as markup."},
  {"s": "<ol class=\"cs-steps\" aria-label=\"How it works\"><li><span>Select a file on your Desktop. (or multiple files)</span></li><li><span>Tap and say what it is</span></li><li><span>Tap again. RichCleaner will take care of it.</span></li></ol>", "c": "NOT-RENDERED", "why": "An interpolated HTML skeleton caught by the lexical scanner (cleaner.js steps): round 145's three steps, drawn, with the user's key in each hole. Parsed as markup; how RichCleaner is used, shown in setup and in the empty window."},
  {"s": "A one-time download. RichCleaner starts listening when it's done.", "c": "INFORMATIONAL", "why": "Round 145 rule 7: the RichScribe row while its voice downloads. Nothing to do and nothing waits on it."},
  {"s": "Accessibility not allowed", "c": "ACTIONABLE", "control": ".cs-row.is-warn .cs-btn", "fixture": null, "why": "Round 145: the sheet's Accessibility row, with Open System Settings beside it (Privacy & Security, Accessibility)."},
  {"s": "Microphone not allowed", "c": "ACTIONABLE", "control": ".cs-row.is-warn .cs-btn", "fixture": null, "why": "Round 145: the sheet's microphone row, with Allow microphone beside it (macOS's prompt, or System Settings once refused)."},
  {"s": "RichScribe is off", "c": "ACTIONABLE", "control": ".cs-row.is-warn .cs-btn", "fixture": null, "why": "Round 145: the sheet's RichScribe row, with Turn on RichScribe beside it, which turns it on in place."},
  {"s": "RichCleaner hears you through RichScribe.", "c": "FRAGMENT", "why": "The second line of the RichScribe is off row (round 145), whose Turn on RichScribe button fixes it."},
  {"s": "So RichCleaner can hear what you say.", "c": "FRAGMENT", "why": "The second line of the Microphone not allowed row (round 145): what it is for. Allow microphone is beside it."},
  {"s": "So RichCleaner can see which Desktop files you selected.", "c": "FRAGMENT", "why": "The second line of the Accessibility not allowed row (round 145): what it is for. Open System Settings is beside it."},
  {"s": "Choose a folder", "c": "CONTROL", "why": "Round 145: the folder row's button (and the notice row's) that opens macOS's folder chooser."},
  {"s": "Choose a folder on , the disk your Desktop is on, so files are moved, never copied.", "c": "ACTIONABLE", "control": ".cs-row[data-row=\"folder\"] .cs-btn", "fixture": null, "why": "Round 145 rule 10: a folder chosen on another disk is refused in the folder row, naming the Desktop's disk; Choose a folder is beside it."},
  {"s": "Choose a folder on the disk your Desktop is on, so files are moved, never copied.", "c": "ACTIONABLE", "control": ".cs-row[data-row=\"folder\"] .cs-btn", "fixture": null, "why": "The same refusal when macOS does not give the disk's name; Choose a folder is beside it."},
  {"s": "Files are sorted into folders inside it. Moved, never copied.", "c": "INFORMATIONAL", "why": "Round 145: the folder row when the folder is there, with Change beside it."},
  {"s": "It was moved, renamed or deleted. Choose where files go.", "c": "ACTIONABLE", "control": ".cs-row[data-row=\"folder\"] .cs-btn", "fixture": null, "why": "Round 145 rule 10: the folder row when the RichCleaner folder is gone; Choose a folder is beside it."},
  {"s": "is on another disk", "c": "FRAGMENT", "why": "Composed with the chosen folder's name (round 145 rule 10): \"Backup/Archive is on another disk\"."},
  {"s": "isn't there anymore", "c": "FRAGMENT", "why": "Composed with the folder's name (round 145 rule 10): \"Documents/RichCleaner isn't there anymore\"."},
  {"s": "Operation state unavailable", "c": "INFORMATIONAL", "why": "cleaner_status could not read the current capture's state (a poisoned lock). The window says it as its quiet row; nothing to do but try again, which every read of the window does."},
  {"s": "Privacy &amp; Security, then Accessibility. RichCleaner notices by itself.", "c": "INFORMATIONAL", "why": "Round 145: shown only while System Settings is open on that pane (Open System Settings opened it); the window reads the answer once a second and moves on by itself, as RichScribe's own wait does."},
  {"s": "Privacy &amp; Security, then Microphone. RichCleaner notices by itself.", "c": "INFORMATIONAL", "why": "Round 145: the microphone row after Allow microphone opened System Settings (asked before and refused); the window reads the answer once a second and moves on by itself."},
  {"s": "Turn on RichOS in System Settings", "c": "INFORMATIONAL", "why": "Round 145: the row's first line while System Settings is open on the pane Open System Settings or Allow microphone opened; the line under it says where, and the window notices the switch by itself."},
  {"s": "macOS is asking if RichOS may use the microphone.", "c": "INFORMATIONAL", "why": "Round 145: the microphone row while macOS's own prompt is up (Answer macOS). The prompt is the control; the window reads its answer by itself."},
  {"s": "RichCleaner can't hear you: the microphone isn't allowed.", "c": "ACTIONABLE", "control": "#cleaner-need .cs-btn", "fixture": null, "why": "Round 145 rule 9: the row under the title bar while RichCleaner is on and the microphone is not allowed, with Allow microphone in it."},
  {"s": "RichCleaner can't listen: RichScribe is off.", "c": "ACTIONABLE", "control": "#cleaner-need .cs-btn", "fixture": null, "why": "Round 145 rule 9: the row under the title bar while RichCleaner is on and RichScribe is off, with Turn on RichScribe in it."},
  {"s": "RichCleaner can't see your Desktop selection: Accessibility isn't allowed.", "c": "ACTIONABLE", "control": "#cleaner-need .cs-btn", "fixture": null, "why": "Round 145 rule 9: the row under the title bar while Accessibility is not allowed, with Open System Settings in it."},
  {"s": "Your RichCleaner folder isn't there anymore, so new files stay on your Desktop.", "c": "ACTIONABLE", "control": "#cleaner-need .cs-btn", "fixture": null, "why": "Round 145 rule 10: the row under the title bar while the folder is gone, with Choose a folder in it."},
  {"s": "RichCleaner is off. Nothing new is filed and everything below stays where it is.", "c": "ACTIONABLE", "control": "#cleaner-need .cs-btn", "fixture": null, "why": "Round 145: turned off with files, one row under the title bar with Turn on in it."},
  {"s": "RichScribe is getting its voice ready", "c": "INFORMATIONAL", "why": "Round 145 rule 7: the RichScribe row's first line while its one-time voice download runs."},
  {"s": "RichScribe is getting its voice ready. RichCleaner starts listening when it's done.", "c": "INFORMATIONAL", "why": "Round 145 rule 7: one quiet row under the title bar while RichCleaner is on and the voice still downloads; Getting ready beside the name."},
  {"s": "RichScribe is on", "c": "INFORMATIONAL", "why": "Round 145 rule 6: a ready item is one line with a check."},
  {"s": "RichCleaner: . Open settings", "c": "CONTROL", "why": "The status button's accessible name (round 145 rule 8), composed with its word (On, Off, Not set up, Getting ready, Needs you); it opens the sheet."},
  {"s": "RichCleaner, needs you", "c": "ACTIONABLE", "control": "#nr-cleaner", "why": "Round 145 rule 9: the rail item's accessible name while RichCleaner is on and needs the user (its gold dot). The item opens RichCleaner's window, whose row and status button fix it."},
  {"s": "RichCleaner · needs you", "c": "ACTIONABLE", "control": "#nr-cleaner", "why": "The same item's tooltip in that state; the item opens RichCleaner's window with the row that fixes it."},
  {"s": "Type or click in the box and tap F to say it.", "c": "ACTIONABLE", "control": "#cleaner-note", "fixture": null, "why": "Round 145: the open note's line under its box, rewritten with the new key when the key is chosen in RichCleaner's settings; the box above it is the control."},
  {"s": "button, input, textarea", "c": "NOT-RENDERED", "why": "A CSS selector (cleaner.js, Tab staying in the open sheet), never shown."},
  // RichCleaner capture, ordinary-folder filing and metadata refusal states.
  {"s":"An archive entry was removed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"An unrelated archive entry changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Another app changed the embedded note. The correction is saved in RichOS","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Another app changed the note inside the file. Your correction is saved in RichOS","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Cancel keeps the note and leaves the file where it is.","c":"ACTIONABLE","why":"The Choosing panel renders Cancel beside this promise; cleaner.js drives the actual renderer and checks its nonce-bound dispatch.","control":"[data-action=\"cancel\"]","fixture":null},
  {"s":"Capture panel unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Checking the file…","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Choose your filing folder in RichCleaner settings","c":"ACTIONABLE","why":"Before capture the error panel offers the settings sheet with Choose a different folder.","control":"[data-action=\"settings\"]","fixture":null},
  {"s":"Choosing a folder…","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"RichCleaner couldn't write down the note. Try again.","c":"ACTIONABLE","control":"the RichCleaner capture key","fixture":null,"why":"The capture panel reports a transcription or note-target failure."},
  {"s":"Allow RichScribe in Accessibility settings, then try again.","c":"ACTIONABLE","control":"macOS Accessibility settings","fixture":null,"why":"The capture panel explains where to restore the permission."},
  {"s":"Voice mode is still listening. Try again when it stops.","c":"ACTIONABLE","control":"the Voice mode stop button, then the RichCleaner capture key","fixture":null,"why":"The capture panel explains why RichScribe did not acquire the microphone."},
  {"s":"Couldn't complete it","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Couldn't save. Your changes are still here","c":"ACTIONABLE","why":"The editable field retains the unsaved text. Editing or leaving the field retries the local save; the window refuses to discard a failed save.","control":"#cleaner-note","fixture":null},
  {"s":"FLAC metadata exceeds the verified limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Filing undone. Your note is kept.","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"File operations are unavailable","c":"INFORMATIONAL","why":"RichCleaner could not acquire the local file operation lock. The note remains in the library."},
  {"s":"Finish or undo this filing before removing its saved note","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Finish the current RichCleaner operation first","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Focus or selection changed. Try again","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Invalid ID3 size","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Invalid PDF update offset","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Invalid panel dimensions","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Locate the original file","c":"CONTROL","why":"Label of the RichCleaner button or native file/folder picker, rather than a separate status."},
  {"s":"Locate the original. Your note is saved.","c":"ACTIONABLE","why":"The Locate button opens the file picker for this exact saved record.","control":".tl-rfile-ask","fixture":null},
  {"s":"The original changed while opening. Try again","c":"ACTIONABLE","why":"Open can be retried against the current library record after a concurrent edit.","control":".tl-rfile-main, [data-action=\"open\"]","fixture":null},
  {"s":"The original moved while opening. Try again","c":"ACTIONABLE","why":"Open can be retried when a file moves between lookup and launch.","control":".tl-rfile-main, [data-action=\"open\"]","fixture":null},
  {"s":"Metadata answer exceeds the safety limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Metadata writing timed out (stop: {stop:?}, reap: {reap:?}, reader: {})","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Missing PDF update offset","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Missing XMP description","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Missing document metadata container","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Multiple XMP descriptions are left unchanged","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Multiple existing descriptions are left unchanged","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Multiple native keyword fields cannot be replaced safely","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Native answer exceeded its size limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Native answer is missing","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Native input unavailable","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Native operation canceled or timed out (stop: {stopped:?}, reap: {reaped:?}, reader: {})","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Native operation failed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Native output unavailable","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Nested SVG metadata is left unchanged","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"No file was selected","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"No staged file","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Note inside the file: current","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Note saved in RichOS only.","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Note saved in RichOS. The note inside the file is older","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Note saved, not filed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"A selected filename is unavailable","c":"INFORMATIONAL","why":"Capture stops before any note or move when the selected original has no usable name."},
  {"s":"Cancel keeps the note and leaves the files where they are.","c":"INFORMATIONAL","why":"Explains the existing Cancel action and its effect on a saved selection."},
  {"s":"Folder choice canceled","c":"NOT-RENDERED","why":"Internal fallback value. Canceled selections settle their saved notes before the folder result can be applied."},
  {"s":"RichCleaner batch {record}","c":"NOT-RENDERED","why":"Local RichDoctor diagnostic with durations and counts. It does not appear in the capture panel."},
  {"s":"RichScribe is busy. Try again when it is ready","c":"INFORMATIONAL","why":"The macOS Service cannot start a second RichScribe session while the owner is busy."},
  {"s":"Select each original only once","c":"INFORMATIONAL","why":"Capture stops when the Desktop selection names the same file twice. The selection remains in Finder."},
  {"s":"Select files on your Desktop","c":"INFORMATIONAL","why":"The Service requires a selection supplied by Finder."},
  {"s":"Select up to {MAX_BATCH_FILES} Desktop files","c":"INFORMATIONAL","why":"The macOS Service reports its selection limit before opening capture."},
  {"s":"Select up to {} Desktop files","c":"INFORMATIONAL","why":"The host rejects a selection outside its supported size before opening capture."},
  {"s":"Still sorting the previous selection","c":"INFORMATIONAL","why":"Another batch is still active. The existing Recent files button provides access to its saved originals."},
  {"s":"The file URL list is unavailable","c":"INFORMATIONAL","why":"The native Service did not receive a file list and did not open capture."},
  {"s":"The note is saved in RichOS only for . See Recent files for details.","c":"ACTIONABLE","why":"The result names how many originals keep the note in RichOS only. Recent files shows the reason on each original.","control":"[data-action=\"library\"]","fixture":null},
  {"s":"The operation ended","c":"NOT-RENDERED","why":"The worker discards a late result after its capture ID is no longer active."},
  {"s":"left in place","c":"FRAGMENT","why":"Counts the originals that stayed where they were after batch cancellation."},
  {"s":"macOS did not supply a list of file URLs","c":"INFORMATIONAL","why":"The native Service did not receive valid file URLs and did not open capture."},
  {"s":"of files in Inbox","c":"FRAGMENT","why":"Shows the verified Inbox count during the existing Inbox-first stage."},
  {"s":"Photoshop metadata exceeds the verified limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Photoshop resource exceeds the verified limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Reopen RichOS to reach Settings","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Rewritten document metadata exceeds its limit","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"RichCleaner lookup receiver ended","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"RichCleaner's app resources are unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"RichOS is starting. Try again when it is ready","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"RichScribe is not connected. Open its settings","c":"ACTIONABLE","why":"Before any record exists the capture error provides RichCleaner settings, with its RichScribe permissions control.","control":"[data-action=\"settings\"]","fixture":null},
  {"s":"RichScribe is starting. Try again when it is ready","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Safely stored in Inbox","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Show in Folder","c":"CONTROL","why":"Label of the RichCleaner button or native file/folder picker, rather than a separate status."},
  {"s":"Still sorting the previous file","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Stored in Inbox","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"<div class=\"rf-det-acts\"></div> <section class=\"rf-sec\"><h3 class=\"rf-sec-t\">Still on your Desktop</h3><p class=\"kd-when\"></p><p> To change that, choose again:</p></section>","c":"NOT-RENDERED","why":"JavaScript HTML template caught as one literal by the lexical scraper (cleaner.js paintDetails, round 140.1). The markup itself is never rendered as prose; its words and controls are exercised by the RichCleaner WebKit suite."},
  {"s":"<div class=\"rf-det-acts\"></div> <section class=\"rf-sec\"><h3 class=\"rf-sec-t\">Where it is</h3><p class=\"rf-path\"></p></section> <section class=\"rf-sec\"><h3 class=\"rf-sec-t\">Filing</h3><p>Changing the note does not move the file. File again asks RichCleaner to choose a folder using this note.</p><div class=\"rf-det-acts\"></div></section>","c":"NOT-RENDERED","why":"JavaScript HTML template caught as one literal by the lexical scraper (cleaner.js paintDetails, round 140.1). The markup itself is never rendered as prose; its words and controls are exercised by the RichCleaner WebKit suite."},
  {"s":"<p class=\"rf-remove-why\">The file stays exactly where it is.</p>","c":"NOT-RENDERED","why":"JavaScript HTML template caught as one literal by the lexical scraper (cleaner.js paintDetails, round 140.1). The markup itself is never rendered as prose; its words and controls are exercised by the RichCleaner WebKit suite."},
  {"s":"<section class=\"rf-sec\"><div class=\"rf-sec-h\"><label class=\"rf-sec-t\" for=\"cleaner-note\">Your note</label><span class=\"rf-sec-s\" id=\"cleaner-save-state\" role=\"status\">Saved</span></div><textarea id=\"cleaner-note\" class=\"rf-edit\" data-id=\"\"></textarea><p>Type or click in the box and tap F to say it.</p></section>","c":"NOT-RENDERED","why":"JavaScript HTML template caught as one literal by the lexical scraper (cleaner.js paintDetails, round 140.1). The markup itself is never rendered as prose; its words and controls are exercised by the RichCleaner WebKit suite."},
  {"s":"A different file has its name now","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the window's one serif line for a waiting file whose name now belongs to a different file. Locate original follows."},
  {"s":"A different file now has this name, so RichCleaner left it on your Desktop. Your note is kept in Recent files.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): Move it now found a different file under the name; the panel offers Recent files beside the sentence.","control":"[data-action=\"library\"]","fixture":null},
  {"s":"Allow RichOS to use the microphone, then tap and talk.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the capture problem for a refused microphone; Allow microphone sits under it (RichScribe's Fix).","control":"[data-action=\"allow-mic\"]","fixture":null},
  {"s":"Check that your microphone is on, then tap and talk.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the capture problem for silence; Sound settings sits under it. The key is drawn between the words.","control":"[data-action=\"sound\"]","fixture":null},
  {"s":"Choose another time below or Edit note to change what you said.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the key on a file already described; the six choices and Edit note are on the same panel.","control":".kd-seg button","fixture":null},
  {"s":"I can't hear anything","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the capture problem's label for silence (RichScribe's own words); the action is the line under it."},
  {"s":"I didn't catch anything","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the capture problem's label for a recording too short to hold words; the action is the line under it."},
  {"s":"I need the microphone to hear you","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the capture problem's label for a refused microphone; the action is the line under it."},
  {"s":"It moves to .","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the folder and the time are inserted for a file already described."},
  {"s":"It's no longer on your Desktop. If you moved or deleted it yourself, there's nothing to do.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): Move it now found the original gone; Locate original sits under it.","control":"[data-action=\"locate\"]","fixture":null},
  {"s":"It's no longer on your Desktop. If you moved or deleted it yourself, there's nothing to do. If not, show RichCleaner where it is.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the window's details for a waiting file that is gone; Locate original sits under it.","control":"[data-action=\"locate\"]","fixture":null},
  {"s":"Move them now","c":"CONTROL","why":"Round 140.1 (RichCleaner): the button that moves every waiting file of a capture at once."},
  {"s":"Not moved: this is a different file now","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the panel's label when Move it now found a different file under the name."},
  {"s":"Note saved. All stay on your Desktop","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the count of files is inserted (several files, Never)."},
  {"s":"Note saved. All stay on your Desktop until","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the count of files and the time are inserted (several files with a time)."},
  {"s":"Nothing was saved and the file stays where it is.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the last line of every capture problem."},
  {"s":"RichCleaner couldn't find it","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the window's one serif line for a waiting file that is gone."},
  {"s":"RichCleaner does not move it.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): a file already described that is set to Never; the next sentence offers the six choices."},
  {"s":"RichCleaner does not move it. You can change that in Recent files.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the saved panel for a file set to Never; Recent files is on the same panel.","control":"[data-action=\"library\"]","fixture":null},
  {"s":"RichCleaner does not move them. You can change that in Recent files.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the saved panel for several files set to Never; Recent files is on the same panel.","control":"[data-action=\"library\"]","fixture":null},
  {"s":"RichCleaner never moves a file it doesn't recognize, so it left your Desktop alone. Your note is kept below. If the file you described is somewhere else, show RichCleaner where it is.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the window's details for a file left alone because a different file has its name; Locate original sits under it.","control":"[data-action=\"locate\"]","fixture":null},
  {"s":"Show on Desktop","c":"CONTROL","why":"Round 140.1 (RichCleaner): the button that shows a waiting or left-alone file on the Desktop."},
  {"s":"Sound settings did not open","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): macOS refused to open Sound settings."},
  {"s":"Still listening. Every word you say is kept.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): where the words go while RichScribe's live preview is paused; the recording goes on."},
  {"s":"Tap and say your note again.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the capture problem's action for a recording too short to hold words; the key is drawn between the words.","control":"the RichCleaner capture key","fixture":null},
  {"s":"That note isn't in RichCleaner anymore, so there is nothing to edit. It may have been removed.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the window's quiet row when Edit note named a note that was removed; OK dismisses it."},
  {"s":"The voice AI is still downloading","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the capture problem's label while the voice AI downloads; the line under it says when to try again."},
  {"s":"Then RichCleaner moves them to .","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the folder is inserted for several files with a time."},
  {"s":"Try again in a few minutes: tap and talk.","c":"ACTIONABLE","why":"Round 140.1 (RichCleaner): the capture problem's action while the voice AI downloads; the key is drawn between the words.","control":"the RichCleaner capture key","fixture":null},
  {"s":"You already described this file","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the panel's label when the key is tapped on a file already described."},
  {"s":"Your note, cleaned up","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the label over a note RichCleaner tidied."},
  {"s":"files are no longer on your Desktop, so they weren't moved. If you moved or deleted them yourself, there's nothing to do.","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the count is inserted when several files of a capture were not found."},
  {"s":"is no longer on your Desktop, so it wasn't moved. If you moved or deleted it yourself, there's nothing to do.","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the file's name is inserted when one file of a capture was not found."},
  {"s":"macOS could not show the file","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): macOS refused to show a left-alone file on the Desktop."},
  {"s":"A different file now has the name , so RichCleaner left it on your Desktop.","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the file's name is inserted when one file of a capture was left alone because a different file has its name."},
  {"s":"It's still on your Desktop, but macOS didn't let RichCleaner move it. RichCleaner tries again in a minute.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the window's details for a waiting file macOS refused to move; RichCleaner retries by itself, and Show on Desktop sits under it."},
  {"s":"RichCleaner couldn't move it","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): the window's one serif line for a waiting file macOS refused to move."},
  {"s":"files weren't moved. What happened to each is below.","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the count is inserted when several files of a capture were not moved for different reasons."},
  {"s":"macOS didn't let RichCleaner move , so it stays on your Desktop.","c":"FRAGMENT","why":"Round 140.1 (RichCleaner): the file's name is inserted when macOS refused to move one file of a capture."},
  {"s":"macOS didn't let RichCleaner move it, so it stays on your Desktop. RichCleaner tries again in a minute.","c":"INFORMATIONAL","why":"Round 140.1 (RichCleaner): Move it now that macOS refused; RichCleaner retries by itself, and Show on Desktop sits beside it."},
  {"s":"Tap F to finish.","c":"ACTIONABLE","why":"Fragment completed with the actual configured key. The same listening panel provides Done as the keyboard fallback.","control":"[data-action=\"finish\"]","fixture":null},
  {"s":"Invalid RichCleaner file ID","c":"INFORMATIONAL","why":"Reports that the library refused an invalid note identifier."},
  {"s":"It moves out of sight right away.","c":"INFORMATIONAL","why":"Explains the Move now choice while the capture panel is listening."},
  {"s":"It stays on your Desktop until .","c":"FRAGMENT","why":"The listening panel inserts the selected move time before the period."},
  {"s":"It stays on your Desktop.","c":"INFORMATIONAL","why":"Explains the Never choice while the capture panel is listening."},
  {"s":"Note saved. It stays on your Desktop","c":"INFORMATIONAL","why":"Confirms the capture saved a note and left the file in place."},
  {"s":"Note saved. On your Desktop until","c":"FRAGMENT","why":"The completion status adds the scheduled time."},
  {"s":"Stays on your Desktop","c":"INFORMATIONAL","why":"The library chip describes a file that has no automatic deadline."},
  {"s":"Still on your Desktop","c":"INFORMATIONAL","why":"Heading for the library group of captured files with pending moves or the Never choice."},
  {"s":"Then RichCleaner moves it to .","c":"FRAGMENT","why":"The completion panel inserts the scheduled destination before the period."},
  {"s":"This file has no scheduled move","c":"INFORMATIONAL","why":"Reports that a move request has no schedule to change."},
  {"s":"Unknown move time","c":"INFORMATIONAL","why":"Reports that the native timing command refused an invalid choice."},
  {"s":"still on your Desktop","c":"FRAGMENT","why":"The batch completion summary supplies the number of files before this phrase."},
  {"s":"The PDF document prefix changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The SVG namespace is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The SVG rendering content changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The Service class is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The Vorbis encoded packets or streams changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The bundled metadata writer is missing. Install the complete RichOS app","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The capture was canceled","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The document metadata container is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The document metadata entry has extra fields that cannot be preserved safely","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The document package declarations are not recognized","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The document's metadata is unexpectedly large","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The embedded keywords did not verify","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The embedded note did not verify. The original was left alone","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The existing XMP keyword structure cannot be changed safely","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file URL type is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file is not FLAC","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file is not Photoshop","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file is signed or encrypted, so its bytes were left unchanged","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file's contents do not match its document type","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The file's contents do not match its filename extension","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The macOS application is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The metadata reader returned no file","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"SVG metadata is beyond the supported file size","c":"NOT-RENDERED","why":"RichFinder counts the skipped file in its coverage. The per-file SVG diagnostic stays in the search corpus."},
  {"s":"The portable metadata reader is unavailable.","c":"NOT-RENDERED","why":"RichFinder counts files it could not read. It does not render the individual portable-reader diagnostic."},
  {"s":"Unsupported native note format","c":"UNREACHABLE","why":"The verification and search callers of read_note pass only formats its match already handles."},
  {"s":"The model connection is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The newly embedded note did not verify","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The filing root is not canonical","c":"NOT-RENDERED","why":"The folder scanner maps this internal refusal to an incomplete folder list."},
  {"s":"The filing root must be absolute","c":"NOT-RENDERED","why":"The folder scanner maps this internal refusal to an incomplete folder list."},
  {"s":"The note exceeds this ZIP file's comment capacity","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The operation was canceled","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The previous PDF metadata update is corrupt","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The recording has no target","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"The selected file URL is unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The selected file changed. Try again","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The staged file changed original content. The original was not replaced","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The staged image or media payload changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"The writer cannot verify this file's media payload","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This PDF has an unsupported leading wrapper","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This RichOS build does not contain RichCleaner. Install the complete app","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This description contains structured metadata that cannot be replaced safely","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This file could not be annotated safely. Your note is saved in RichOS","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This file has an operation to recover first","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This file type has no supported in-file note field","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"This is a different file. Select the original; its saved note has not changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Turn on RichCleaner in RichOS Settings first","c":"ACTIONABLE","why":"The Service refuses when disabled. RichCleaner remains reachable through the Settings menu.","control":"#set-cleaner-open","fixture":null},
  {"s":"Turn on RichScribe first","c":"ACTIONABLE","why":"RichCleaner settings provides Change the key in RichScribe and Open RichScribe permissions, which open that same settings sheet.","control":"[data-cleaner=\"scribe\"]","fixture":null},
  {"s":"Unknown Settings surface","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Unknown capture action","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Unknown file action","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Unrelated FLAC metadata changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Unrelated Photoshop resources changed","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Unsupported audio type","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"Writer output unavailable","c":"INFORMATIONAL","why":"Defensive native or command failure returned when the operation cannot proceed. It is a refusal, with no separate user instruction."},
  {"s":"Writing it down…","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"macOS could not open the file","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s":"macOS services are unavailable","c":"INFORMATIONAL","why":"RichCleaner reports the current operation or a declined file mutation. The saved note and original are retained; this sentence asks for no separate user action. Native-only conditions need packaged coverage; cleaner.js checks the ordinary rendered outcomes."},
  {"s": "Rich and the team do their work on your Claude account. Claude limits how much each account can do in .", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. accounts.js: the sheet's lede with one account, \"in a week\" or \"in 5 hours and in a week\". tests/accounts.js renders it in both themes with contrast computed."},
  {"s": "Rich’s agents keep working through the limit. When the is spent, Claude Code turns them away until it resets and Rich tells you.", "c": "ACTIONABLE", "control": "#quota-enabled", "fixture": null, "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the one-account off card (round 16), \"five-hour window\" or \"week\"; the switch beside the sentence turns the pause on."},
  {"s": "Rich’s agents keep working through the line. If five-hour window runs out, the step Claude Code turns away runs again on the next account with room.", "c": "ACTIONABLE", "control": "#quota-enabled", "fixture": null, "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the off card's first sentence with two or more accounts (round 16), drawn while the account in use has a five-hour window; the switch is above it."},
  {"s": "Rich’s agents keep working.", "c": "ACTIONABLE", "control": "#quota-enabled", "fixture": null, "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the off card's first sentence with two or more accounts and no five-hour window; the switch is above it."},
  {"s": "Rich still switches at the weekly line of %.", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the off card's closing sentence with two or more accounts (round 16); it says what still happens, nothing to act on."},
  {"s": "and the pause acts only on a number. Rather than wait on Claude Code, Rich’s agents keep working; the pause acts again once a reading shows .", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the no-reading card (quota.rs Admission::NoReading), ending \"the five-hour window past N%\" or \"the week at 99%\". Nothing is held, so nothing is asked of the user."},
  {"s": "weekly window is at . Agents pause the moment it reaches <b>%</b>, until the week resets.", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the on card with one account and no five-hour window, after the account's label. tests/quota.js renders it in both themes."},
  {"s": "weekly window is at . At <b>%</b>, every agent’s next step runs on <b></b>, the account whose week ends soonest. Nothing stops.", "c": "INFORMATIONAL", "why": "The CEO, 2026-10-31: \"If no 5-hour-limit data, then don't show/don't handle it.\" The same state with the five-hour words made conditional on the account having a five-hour window. quota.js: the on card with two or more accounts and no five-hour window on the account in use, after its label."},
  {"s":"no channel conversation","c":"NOT-RENDERED","why":"codex_sink in main.rs refuses a malformed watcher event. Its only consumer is codex_watch.rs's Sink worker, which logs a changed failure with eprintln and retains the source. This is never returned to the webview."},
  {"s":"channel company is no longer registered","c":"NOT-RENDERED","why":"codex_sink in main.rs holds a channel whose ledger company is unavailable. The codex_watch.rs Sink worker logs the changed failure with eprintln and retries the retained source. This is never returned to the webview."},
  {"s":"Codex work is saved until its project has a registered company","c":"NOT-RENDERED","why":"The Codex watcher logs why it cannot resolve the project's company and retries the saved input on later polls."},
  {"s":"Codex work is saved while its company move is pending","c":"NOT-RENDERED","why":"The Codex watcher holds this conversation's saved work for the next repair attempt."},
  {"s":"This conversation's company move will retry when RichOS next opens.","c":"INFORMATIONAL","why":"A pending repair temporarily holds this conversation's provider session."},
  {"s": "Transcript could not be opened.", "c": "ACTIONABLE", "control": ".cc-read-again", "fixture": "calls-transcript", "why": "Try again reopens the selected call's transcript."},
  {"s": "Approximate playback, up to 30 seconds.", "c": "INFORMATIONAL", "why": "Tells him the length of the fallback clip."},
  {"s": "Playback could not start.", "c": "INFORMATIONAL", "why": "Reports a failed player start alongside the same playback button."},
  {"s": "Playing the passage.", "c": "INFORMATIONAL", "why": "Identifies a clip playing on the call page."},
  {"s": "Recording unavailable. The transcript is below.", "c": "INFORMATIONAL", "why": "Text remains readable when the recording is gone."},
  {"s": "That passage is unavailable. The transcript is below.", "c": "INFORMATIONAL", "why": "Transcript is already expanded at this notice. The selected line could not be matched."},
  {"s": "This passage is no longer available. Reopen the call.", "c": "ACTIONABLE", "control": "[data-cc-back]", "fixture": null, "why": "A recording moved or disappeared after the call was opened. Back returns to the list."},
  {"s": "Answer questions across hundreds of meetings", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Automatically organize meetings", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "How Rich handles your meetings", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "How should Rich handle your meetings?", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "No choice is needed. You can change this in RichBrief settings.", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Prepare for upcoming meetings automatically", "c": "INFORMATIONAL", "why": "Describes the behavior included in each meeting help level. The column controls select the level."},
  {"s": "Have previous decisions and outstanding commitments ready before a call", "c": "INFORMATIONAL", "why": "Describes the behavior included in each meeting help level. The column controls select the level."},
  {"s": "Give a daily briefing when something deserves attention", "c": "INFORMATIONAL", "why": "Describes the behavior included in each meeting help level. The column controls select the level."},
  {"s": "Prepare a list of earlier calls before a meeting", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Search meeting history", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Warn immediately if recording fails", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Flag conflicting decisions proactively", "c": "INFORMATIONAL", "why": "A confirmed change is offered only at the most proactive level."},
  {"s": "Notify you of unintentionally missed recordings", "c": "INFORMATIONAL", "why": "Describes meeting help in the first notes panel and RichBrief settings."},
  {"s": "Your choice couldn’t be saved. Try again.", "c": "ACTIONABLE", "control": ".rb-cmp button", "fixture": null, "why": "The prior choice stays active and the same controls allow another attempt."},
  {"s": "saving the meeting comparison", "c": "NOT-RENDERED", "why": "Log context for a failed local settings write."},
  {"s": "<p class=\"fl-pp\"><b></b></p><p class=\"fl-lead\"></p><p class=\"fl-srcs\"></p><div class=\"fl-page-foot\"><button type=\"button\" class=\"desk-btn\" data-act=\"find-earlier\">Find earlier calls</button></div>", "c": "ACTIONABLE", "control": ".fl-page-foot button", "fixture": null, "why": "The footer opens the earlier calls behind the current meeting."},
  {"s": "Earlier calls (one line ready)", "c": "ACTIONABLE", "control": ".fl-earlier", "fixture": null, "why": "The marked button reveals the prepared line after a press."},
  {"s": "Find earlier calls", "c": "ACTIONABLE", "control": ".cc-earlier-options button", "fixture": null, "why": "Search by hand when there is no reliable match."},
  {"s": "The earlier calls are no longer available.", "c": "ACTIONABLE", "control": ".cc-earlier-options button", "fixture": null, "why": "Find earlier calls lets the user search the current list."},
  {"s": "This meeting prompt has changed.", "c": "INFORMATIONAL", "why": "An expired prompt cannot open another invitation's matches."},
  {"s": "What might blindside me in my next meeting? Start with our earlier calls on", "c": "INFORMATIONAL", "why": "The start of the requested question in company chat. Only dates from earlier calls are added."},
  {"s": "What might blindside me?", "c": "ACTIONABLE", "control": ".cc-earlier-options button:last-child", "fixture": null, "why": "Ask in the matching company or supply the missing context."},
  {"s": "Some calls could not be searched.", "c": "ACTIONABLE", "control": ".cc-search-retry", "fixture": "calls-search", "why": "The list and palette both offer another search of these calls."},
  {"s": "No calls in this view.", "c": "INFORMATIONAL", "why": "Empty company or recording filter."},
  {"s": "Close the quotation marks in your search.", "c": "ACTIONABLE", "control": "#cc-query", "fixture": "calls-quotes", "why": "The search box can be edited directly."},
  {"s":"Ask about these calls","c":"CONTROL","why":"Label on the question field."},
  {"s":"Company for this question","c":"CONTROL","why":"Label on the destination picker."},
  {"s":"Transcript counts unavailable. Number actually searched unknown.","c":"INFORMATIONAL","why":"The answer must disclose an unavailable company history."},
  {"s":"Open in the record. Completion hasn’t been confirmed.","c":"INFORMATIONAL","why":"A dated action still open beside the verified passage. Done is next to it."},
  {"s":"Number actually searched unknown","c":"INFORMATIONAL","why":"The app cannot verify which calls the tools searched."},
  {"s":"Open the call list","c":"CONTROL","why":"Button in the existing wait band."},
  {"s":"This question could not be sent. Try again.","c":"ACTIONABLE","control":".cc-question button[type=submit]","fixture":"calls-question","why":"A failed send keeps the question and chosen company for a retry."},
  {"s": "Meeting passages · newest first", "c": "INFORMATIONAL", "why": "The label above the dated sources for this answer."},
  {"s": "After a call, Rich may also point out a decision that replaces an earlier one.", "c": "INFORMATIONAL", "why": "Describes Proactive in the next meeting example."},
  {"s": ":scope > .cc-coverage", "c": "NOT-RENDERED", "why": "Selects the count for this reply."},
  {"s": ":scope > .rb-dated", "c": "NOT-RENDERED", "why": "Selects the dated passages in this reply."},
  {"s": ":scope > .rb-more", "c": "NOT-RENDERED", "why": "Places counted coverage before More."},
  {"s": "Rich is working on your meeting question", "c": "INFORMATIONAL", "why": "The current question is pending in this conversation."},
  {"s":"Transcripts at the time of your question","c":"INFORMATIONAL","why":"The scope of the app count."},
  {"s":"partial or flagged","c":"FRAGMENT","why":"The number of calls with a transcript and a warning."},
  {"s": "No calls match “", "c": "FRAGMENT", "why": "Introduces the search text on an empty result."},
  {"s": "Search calls again", "c": "CONTROL", "why": "Retries the palette search."},
  {"s": "Search your calls", "c": "CONTROL", "why": "Label for the call search box."},
  {"s": "Without full notes", "c": "CONTROL", "why": "Filter to calls with incomplete notes."},
  {"s": "result-item srch-hit srch-nav srch-call", "c": "NOT-RENDERED", "why": "CSS classes on the palette result."},
  {"s": "The call list could not be read.", "c": "NOT-RENDERED", "why": "The bridge rejection is handled by the list or notes retry control."},
  {"s": "Calls could not be loaded.", "c": "ACTIONABLE", "control": "[data-cc-reload]", "fixture": "calls-list", "why": "Try again reloads the affected recording history or notes."},
  {"s": "Call list incomplete.", "c": "INFORMATIONAL", "why": "The palette is showing matches from readable calls. The list offers a reload."},
  {"s": "Some calls could not be read.", "c": "ACTIONABLE", "control": "[data-cc-reload]", "fixture": "calls-partial", "why": "Try again reloads the affected recording history or notes."},
  {"s": "These notes could not be opened.", "c": "ACTIONABLE", "control": "[data-cc-read]", "fixture": "calls-notes", "why": "Try again reloads the affected recording history or notes."},
  {"s": "first rows mounted", "c": "NOT-RENDERED", "why": "Duration label in local RichBrief list diagnostics."},
  // Round 146: which company a call belongs to (call-filing.js, the panel's company line and
  // question, call_filing_host.rs).
  {"s": "\" data-act=\"pick\" aria-haspopup=\"listbox\" aria-expanded=\"", "c": "FRAGMENT", "why": "The company button's markup on RichBrief's prompt and recording panel (round 146); its label is the company or Choose now."},
  {"s": "\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\">", "c": "FRAGMENT", "why": "The call-filing icons' SVG markup (folder, person, clock, sparkle, warning, check)."},
  {"s": "\"><button type=\"button\" class=\"nav-thread chat-list-row-button\" title=\"", "c": "FRAGMENT", "why": "The sidebar row markup for a held call's question and for the link in the other company; its title and sub line are the call's."},
  {"s": "**Not filed yet.** Nothing from this call is in any company. {}", "c": "INFORMATIONAL", "why": "The phone's view of a held call: says it is in no company yet, with the call's notes after it and its question card below, where the answer is."},
  {"s": ":scope > .question-row", "c": "NOT-RENDERED", "why": "The selector that keeps the current filing question mounted while calls load."},
  {"s": ":scope > .tl-prose", "c": "NOT-RENDERED", "why": "A CSS selector the filing line uses to sit above the notes."},
  {"s": "</p><p class=\"pane-line\"><b>This call lives in", "c": "FRAGMENT", "why": "The link page in the other company: \"This call lives in <company>. <other> was part of it...\", with Open it and Move it buttons below."},
  {"s": "<b>Not a company call.</b> Kept here in RichBrief, in no company.", "c": "INFORMATIONAL", "why": "The filing line of a call in no company: a normal final state, not a request. Change sits beside it."},
  {"s": "<b>Not filed yet.</b> Nothing from this call is in any company.", "c": "INFORMATIONAL", "why": "The filing line on a held call's page: nothing from it is in any company. The question card is directly below it."},
  {"s": "<b>The call could not be moved.</b> All of it is still in", "c": "FRAGMENT", "why": "The failed move's line, finished with the company the whole call is still in; Try again sits beside it."},
  {"s": "<button type=\"button\" class=\"desk-btn\" data-cc-act=\"", "c": "FRAGMENT", "why": "The filing line's buttons (Change, That's right, Try again)."},
  {"s": "<button type=\"button\" class=\"fl-ask-o", "c": "FRAGMENT", "why": "An answer on the panel's company question: a company, or Not a company call."},
  {"s": "<button type=\"button\" role=\"option\" class=\"", "c": "FRAGMENT", "why": "An entry of the filing line's list of companies."},
  {"s": "<button type=\"button\" role=\"option\" class=\"fl-pick-o\" data-pick=\"", "c": "FRAGMENT", "why": "An entry of the panel's list of companies."},
  {"s": "<div class=\"cc-menu\" role=\"listbox\" aria-label=\"Move the whole call to\"><p class=\"cc-menu-h\">Move the whole call to</p>", "c": "FRAGMENT", "why": "The filing line's list, headed Move the whole call to; the entries are the companies and Not a company call."},
  {"s": "<div class=\"fl-pick\" role=\"listbox\" aria-label=\"File this call under\"><p class=\"fl-pick-h\">File this call under</p>", "c": "FRAGMENT", "why": "The panel's list, headed File this call under; the entries are the companies and Not a company call."},
  {"s": "<div class=\"nav-thread-row chat-list-row", "c": "FRAGMENT", "why": "The sidebar row markup for a held call's question and for the link in the other company."},
  {"s": "<p class=\"cc-menu-f\">The recording, the transcript, the notes and what Rich learned from them all move. Nothing stays behind.</p></div>", "c": "INFORMATIONAL", "why": "Under the filing line's list: says a move takes the whole call."},
  {"s": "<span class=\"cc-tag\">Rich’s guess</span>Filed under <b>", "c": "FRAGMENT", "why": "A guess's filing line: \"Rich's guess Filed under <company>. From what was said: ...\", with That's right and Change beside it."},
  {"s": "Call filing is not available in this build.", "c": "UNREACHABLE", "why": "Every build starts call filing at launch (main.rs `call_filing_host::start`), so no command reaches this answer."},
  {"s": "Decide after the call", "c": "CONTROL", "why": "An entry of the panel's list while the call is held."},
  {"s": "Filed under {}.", "c": "NOT-RENDERED", "why": "Returned to Rich's file_call or remember_call_rule tool, never drawn: Rich words his reply to the CEO from it."},
  {"s": "Kept as not a company call.", "c": "INFORMATIONAL", "why": "The panel's card after he answered Not a company call; Open the notes and Close are on it, and it leaves by itself."},
  {"s": "Moving the whole call to <b>", "c": "FRAGMENT", "why": "The filing line while a move runs: \"Moving the whole call to <company>...\"."},
  {"s": "Not a company call", "c": "CONTROL", "why": "An entry of every list of companies, and the answer on the question."},
  {"s": "Not a company call, kept in RichBrief.", "c": "NOT-RENDERED", "why": "Returned to Rich's file_call or remember_call_rule tool, never drawn: Rich words his reply to the CEO from it."},
  {"s": "Not filed yet", "c": "INFORMATIONAL", "why": "Your calls: a held call whose question is not open yet (its notes are still being prepared)."},
  {"s": "Notes stay in RichBrief.", "c": "INFORMATIONAL", "why": "The prompt's company line for a call he has said is not a company call; the button beside it changes it."},
  {"s": "Pick a company or Not a company call.", "c": "UNREACHABLE", "why": "The filing line's list never offers Decide after the call, so no press sends a held choice to call_filing_move."},
  {"s": "Pick where this call goes first, then ask Rich.", "c": "ACTIONABLE", "control": ".fl-rec-co", "fixture": null, "why": "Ask Rich on a held call: the company button sits in the same recording panel."},
  {"s": "Rich files it after the call.", "c": "INFORMATIONAL", "why": "The prompt's company line, and the panel's note, for a call nothing has decided yet; the button beside it chooses now."},
  {"s": "Rich files it or asks you once", "c": "INFORMATIONAL", "why": "Under Decide after the call in the panel's list."},
  {"s": "RichBrief · Which company?", "c": "CONTROL", "why": "The sub line of a held call's row under Needs you; the row opens the call and its question."},
  {"s": "Stays in RichBrief, in no company", "c": "INFORMATIONAL", "why": "Under Not a company call in each list."},
  {"s": "Taking the whole call out of <b>", "c": "FRAGMENT", "why": "The filing line while a move into no company runs: \"Taking the whole call out of <company>...\"."},
  {"s": "That answer is not on the question.", "c": "INFORMATIONAL", "why": "The panel's question card says so if the answer offered no longer matches the open question; the card's answers stay."},
  {"s": "That call has changed.", "c": "NOT-RENDERED", "why": "meeting_call_company refuses a choice for a panel that moved on; the panel's own invoke drops the error and redraws from Rust."},
  {"s": "That call is not filed yet.", "c": "NOT-RENDERED", "why": "call_filing_confirm refuses a held call; That's right is drawn only on a filed guess."},
  {"s": "That call is not in RichBrief.", "c": "NOT-RENDERED", "why": "A move or confirm for a call that no longer exists; the window refreshes from Rust instead of showing it."},
  {"s": "That company is not in RichOS.", "c": "INFORMATIONAL", "why": "A choice or answer naming a company that was removed meanwhile; the list or card it came from stays, with the current companies."},
  {"s": "The call could not be moved and all of it is still where it was: {why}", "c": "NOT-RENDERED", "why": "Returned to Rich's file_call or remember_call_rule tool, never drawn: Rich words his reply to the CEO from it."},
  {"s": "This call is not in RichBrief.", "c": "NOT-RENDERED", "why": "The phone asked for a held call that is gone; the phone's list no longer holds it."},
  {"s": "This question was already answered.", "c": "INFORMATIONAL", "why": "The panel's question card when the question was answered on another surface first; the call is filed and the card goes."},
  {"s": "Where this call is filed", "c": "INFORMATIONAL", "why": "The accessible name of the filing line's group."},
  {"s": "has a link to this call, not a copy.", "c": "FRAGMENT", "why": "Ends the home company's filing line: \"<other company> has a link to this call, not a copy.\""},
  {"s": "was part of it, so it is listed here. Nothing from the call is kept in", "c": "FRAGMENT", "why": "The link page's sentence, finished with the other company's name."},
  {"s": "{why}; putting the recordings back failed too: {e}", "c": "NOT-RENDERED", "why": "Logged and returned to Rich's tool; the filing line shows only that the call could not be moved."},
  {"s": "{} or {}. Rich asks after the call.", "c": "INFORMATIONAL", "why": "The prompt's company line when two of his companies are in the meeting; Choose now sits beside it."},
  // Rounds 98 and 99, the RichBrief and RichGlance rail pages.
  {"s":"A fast picture viewer","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"A whole web page or a long list in one picture. RichGlance scrolls it for you or you scroll it yourself.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"After a capture","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Arrows, text, boxes, highlights and numbered steps. Black out what is private, crop, then copy it or save a PNG.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Capture an area, a window or a whole screen. A magnifier and the arrow keys place each corner one pixel at a time.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Capture from any app","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Capture, mark up and share screenshots and open any picture in an instant","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Checking image viewer choices with macOS…","c":"INFORMATIONAL","why":"This transient status confirms a press while the existing action opens or checks its state."},
  {"s":"Choices for each picture format are in RichFiles.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Choose what Return does after you select a target.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Double-click a supported image in Finder, on the Desktop or in RichFiles to open it in RichGlance.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Exact to the pixel","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"It works from any app:","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Meetings on this account won’t prompt from the calendar. Calls are still detected from the microphone and Start meeting notes is right here.","c":"INFORMATIONAL","why":"The calendar notice explains which meeting prompts are still available during reconnection."},
  {"s":"Open in Editor","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Open the notes","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Opening {name} in the text editor.","c":"INFORMATIONAL","why":"Output confirms that macOS accepted the request to open the Markdown file in the text editor."},
  {"s":"Opening RichFiles Settings…","c":"INFORMATIONAL","why":"This transient status confirms a press while the existing action opens or checks its state."},
  {"s":"Opening the notes…","c":"INFORMATIONAL","why":"This transient status confirms a press while the existing action opens or checks its state."},
  {"s":"Opens PNG, JPEG, HEIC, WebP, GIF and six more kinds. Left and Right step through the folder.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"Pause meeting prompts","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Rich put them in the meeting’s chat.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"RichBrief couldn’t prepare your meeting notes.","c":"INFORMATIONAL","why":"The page reports preparation failure. Rich delivers any saved-recording retry in the meeting chat."},
  {"s":"RichBrief stops asking when a call starts. A recording that is already running keeps going.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"RichBrief · recording","c":"INFORMATIONAL","why":"The rail tooltip describes the current recording dot wherever the user is."},
  {"s":"RichBrief, recording a meeting","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Capture when RichOS is quit","c":"CONTROL","why":"Label of the background capture switch on the RichGlance page."},
  {"s":"Show RichGlance in the menu bar","c":"CONTROL","why":"Label of the menu bar switch on the RichGlance page."},
  {"s":"Start at login and capture from any app.","c":"INFORMATIONAL","why":"Describes what the background capture switch enables."},
  {"s":"Allow RichGlance Capture in Login Items to use it when RichOS is quit.","c":"ACTIONABLE","why":"The button goes directly to macOS Login Items settings.","control":"#gp-login-items","fixture":"richglance-rail-page"},
  {"s":"Open Login Items Settings","c":"CONTROL","why":"Opens the macOS settings for the registered login item."},
  {"s":"Opening Login Items Settings…","c":"INFORMATIONAL","why":"Reports that macOS settings are opening."},
  {"s":"Cancel Capture Request","c":"CONTROL","why":"Withdraws the request to run RichGlance Capture while macOS approval is pending."},
  {"s":"Login Items settings are available on macOS.","c":"UNREACHABLE","why":"The button appears only when macOS's RichGlance Capture helper reports that it needs approval."},
  {"s":"RichGlance Capture could not be registered. Turn it on to try again.","c":"ACTIONABLE","why":"The switch can retry registration.","control":"#gp-background","fixture":"richglance-rail-unregistered"},
  {"s":"RichGlance Capture could not start. Turn it on to try again.","c":"ACTIONABLE","why":"The switch can retry starting the login item.","control":"#gp-background","fixture":"richglance-rail-stopped"},
  {"s":"RichGlance could not reach the window.","c":"UNREACHABLE","why":"The Capture button only exists in the main webview. The native command rejects other windows."},
  {"s":"RichGlance could not start a capture.","c":"ACTIONABLE","why":"Capture stays enabled so the user can try again.","control":"#gp-capture","fixture":"richglance-rail-page"},
  {"s":"RichGlance is the screenshot tool and picture viewer that comes with RichOS.","c":"INFORMATIONAL","why":"The approved page copy describes the tool, its settings or how it is used."},
  {"s":"RichGlance opens of formats.","c":"FRAGMENT","why":"The two counts between these words come from the verified macOS file associations."},
  {"s":"The meeting’s chat is unavailable.","c":"INFORMATIONAL","why":"The notice reports a chat that could not be located in the sidebar."},
  {"s":"Turn Off and Delete","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Turn on Capture from any app to start one with a shortcut","c":"ACTIONABLE","why":"The switch beside the shortcut enables launching a capture from other apps.","control":"#gp-shortcut","fixture":"richglance-rail-page"},
  {"s":"Turning off Recent Captures deletes the originals and editable marks it kept on this Mac.","c":"ACTIONABLE","why":"Cancel and Turn Off and Delete stay next to the consequence of deleting history.","control":"#gp-history-keep, #gp-history-remove","fixture":"richglance-rail-delete"},
  {"s":"Use RichGlance as my default image viewer","c":"CONTROL","why":"The rail page names its existing action, setting or group of controls."},
  {"s":"Your notes are ready","c":"ACTIONABLE","why":"Open the notes takes the user to the delivered message in its chat.","control":"#bp-open","fixture":"richbrief-rail-notes"},
  {"s":"press its shortcut, pick what you want on the screen and the picture is on your clipboard or open in the editor, ready to mark up.","c":"ACTIONABLE","why":"Capture starts the same operation on this page and the switch enables the shortcut in other apps.","control":"#gp-capture, #gp-shortcut","fixture":"richglance-rail-page"},
  // Meeting and search states brought into the current source inventory by the v1.3.0 sync.
  {"s": "Recording saved. Finishing setup for your notes…", "c": "INFORMATIONAL", "why": "The saved recording waits for an in-progress setup download. The meeting-notes suite exercises this status."},
  {"s": "RichBrief couldn't start the retry. Your recording is still saved.", "c": "INFORMATIONAL", "why": "The retry could not start and the existing button remains available in the original conversation."},
  {"s": "This saved meeting can't be retried here.", "c": "INFORMATIONAL", "why": "A stale or out-of-scope retry is refused without reading another conversation's recording."},
  {"s": "the call transcription model is not installed yet", "c": "NOT-RENDERED", "why": "Internal transcription failure reason in the local log; the conversation receives the saved-recording recovery message."},
  {"s": "the transcription ended with {status}", "c": "NOT-RENDERED", "why": "Internal exit status in the local log; raw pipeline output does not become a conversation message."},
  {"s": "<button type=\"button\" class=\"desk-btn", "c": "NOT-RENDERED", "why": "A concatenated meeting UI HTML template fragment caught by the lexical scanner. The markup is never shown as prose; meeting-notes.js and meeting-panel.js exercise its real controls."},
  {"s": "<span class=\"set-row-text\"><span class=\"set-name\" id=\"mn-start-name\">Start meeting notes</span><span class=\"set-row-state\" id=\"mn-start-state\" hidden></span></span></button><div class=\"set-row\" id=\"mn-pause-row\"><span class=\"set-name\" id=\"mn-pause-label\">Pause meeting prompts</span><button class=\"sw\" id=\"mn-pause\" type=\"button\" role=\"switch\" aria-checked=\"false\" aria-labelledby=\"mn-pause-label\"></button></div><div class=\"set-rule\" role=\"presentation\"></div>", "c": "NOT-RENDERED", "why": "A concatenated meeting UI HTML template fragment caught by the lexical scanner. The markup is never shown as prose; meeting-notes.js and meeting-panel.js exercise its real controls."},
  {"s": "Close the quote or remove it; with Require quoted text checked, nothing is relaxed on a guess.", "c": "ACTIONABLE", "control": "#search-input", "fixture": null, "why": "The strict-search invalid-quote explanation is beside the search field that corrects it; search-documents.js exercises the unpaired quote."},
  {"s": "Meeting notes are not available in this build.", "c": "NOT-RENDERED", "why": "Defensive meeting command refusal. The UI invokes only supported commands and fixed answer tokens; invocation errors are logged by its bridge wrapper, never printed as this string."},
  {"s": "Meeting prompts paused &middot;", "c": "FRAGMENT", "why": "The paused chip status before its Resume control. The HTML entity is retained by this scanner; meeting-notes.js exercises the whole chip."},
  {"s": "Not this one", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "Preparing your meeting notes…", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "RichOS meeting notes", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "RichBrief meeting prompt", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "RichBrief meeting prompt, set aside", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "RichBrief: recording meeting", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "RichBrief: starting meeting notes", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "Start meeting notes", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "Starts in 1 minute.", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "Starts in {n} minutes.", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "Stop meeting notes", "c": "CONTROL", "why": "Meeting panel window/accessibility title or meeting action label. The meeting-panel and meeting-notes suites drive these controls."},
  {"s": "This Mac would not open it: {e}", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "it exited with {status}", "c": "NOT-RENDERED", "why": "A watcher or calendar-sync diagnostic returned to the monitor thread and logged on stderr. It is not shown in a window."},
  {"s": "Calendar sign-in didn’t finish. Try reconnecting again.", "c": "ACTIONABLE", "control": "#mn-calendar-recovery button", "why": "The same account's reconnect button becomes available again. The meeting-notes suite drives this recovery."},
  {"s": "Couldn’t open your browser. Open this address to sign in:", "c": "INFORMATIONAL", "why": "The active provider sign-in address is selectable in the existing calendar recovery notice."},
  {"s": "Calls are still detected from the microphone and Start meeting notes is in Settings.", "c": "INFORMATIONAL", "why": "The calendar warning explains what is still available while sign-in is interrupted."},
  {"s": "Finish signing in in your browser…", "c": "CONTROL", "why": "Temporary label of the disabled reconnect button while the existing provider consent is open."},
  {"s": "Finish signing in to the other calendar first.", "c": "INFORMATIONAL", "why": "A concurrent request is refused while the already-open sign-in owns calendar recovery."},
  {"s": "is disconnected, so meetings on this account won’t prompt from the calendar.", "c": "ACTIONABLE", "control": "#mn-calendar-recovery button", "why": "The same card names the provider and opens sign-in for that account. The meeting-notes suite drives it."},
  {"s": "the command took too long", "c": "NOT-RENDERED", "why": "Calendar and meeting excerpt callers translate the bounded process timeout into their existing status."},
  {"s": "reaping the bounded command", "c": "NOT-RENDERED", "why": "Process cleanup diagnostic written to stderr by the meeting host."},
  {"s": "stopping the bounded command", "c": "NOT-RENDERED", "why": "Process cleanup diagnostic written to stderr by the meeting host."},
  {"s": "the installed calendar service is unavailable", "c": "NOT-RENDERED", "why": "The calendar worker logs why it could not start. The notice uses the general reconnect failure copy."},
  {"s": "the transcription took longer than an hour", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "this build has no transcription service installed", "c": "INFORMATIONAL", "why": "Meeting progress, calendar timing or a failed operation reported without a separate user instruction. Transcription failures accompany the saved-recording message; search open failures appear on the result row."},
  {"s": "unknown meeting notes press {other}", "c": "NOT-RENDERED", "why": "Defensive refusal of a Start or Stop meeting notes press with an intent the app never sends (meeting-notes.js sends only start and finish); never printed as this string."},
  {"s": "unknown answer {other}", "c": "NOT-RENDERED", "why": "Defensive meeting command refusal. The UI invokes only supported commands and fixed answer tokens; invocation errors are logged by its bridge wrapper, never printed as this string."},

  {"s": "<div class=\"n\"><span class=\"v\"></span><small></small></div><div class=\"l\">in the last 30 days</div>", "c": "FRAGMENT", "why": "Markup of the home screen's SwearMeter signal (round 73, ui/swearmeter.js), assigned to innerHTML: the number, its unit and the caps line \"in the last 30 days\". A count, shown only while Show SwearMeter is on; it asks for nothing. ui/tests/home-standard.js and swearmeter.js read the rendered signal."},
  {"s": "<div class=\"swear-head\"><span class=\"swear-title\">SwearMeter</span><span class=\"swear-range\">Last 30 days</span></div><p class=\"swear-state\" data-k=\"state\" hidden></p><div data-k=\"body\"><div class=\"swear-hero\"><b class=\"swear-big\" data-k=\"big\"></b><span class=\"swear-unit\" data-k=\"unit\"></span></div><dl class=\"swear-totals\"><dt>A day, on average</dt><dd data-k=\"avg\"></dd><dt>All time</dt><dd data-k=\"all\"></dd></dl><div class=\"swear-sub\">By month</div><ol class=\"swear-months\" data-k=\"months\"></ol><button type=\"button\" class=\"swear-more\" data-k=\"more\"><span data-k=\"more-label\"></span><svg viewBox=\"0 0 12 12\" aria-hidden=\"true\"><path d=\"M2.5 4.5 6 8l3.5-3.5\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg></button></div><p class=\"swear-foot\" data-k=\"foot\"></p>", "c": "FRAGMENT", "why": "Markup of the rail's SwearMeter card (round 73, ui/swearmeter.js), assigned to innerHTML and never shown as one string. Its one control, the reveal button, is in the same card, and ui/tests/home-standard.js walks the rendered card."},
  {"s": "Show the last", "c": "FRAGMENT", "why": "The start of the SwearMeter card's reveal button once every month is shown (\"Show the last 6 months only\"); the button itself is the control."},
  {"s": "Words matched in your RichOS, Claude Code and Codex history. English dictionary.", "c": "INFORMATIONAL", "why": "The scope line at the foot of the rail's SwearMeter card: where the counted words come from and which dictionary. It asks for no action."},
  {"s": "input, textarea, select, [contenteditable]:not([contenteditable='false'])", "c": "NOT-RENDERED", "why": "A closest() selector: Space typed in a field that takes text never opens Talk to Rich (home.js onHomeKey). Never displayed."},
  // ---- Your openings (round 74, the CEO's order of 2026-11-14): the gallery, the catalog's names and lines ----
  {"s": "A Hundred Lights", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "A Thousand Lights", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "Every Job, a Light", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "Fresh from the Update", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "One Year with Rich", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "The First Job", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "The Ruled Standard", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "The Thousandth Start", "c": "INFORMATIONAL", "why": "An opening's name (ui/openings-catalog.js, round 74): shown on its card in Your openings and on the line the held opening screen shows. It names what is his; the card's own buttons (Play, Make it my opening, Save image) are the controls."},
  {"s": "AI power harnessed", "c": "INFORMATIONAL", "why": "A ladder's title over its cards in Your openings (round 74, ui/openings-catalog.js). A heading; it asks for nothing."},
  {"s": "The two openings", "c": "INFORMATIONAL", "why": "A ladder's title over its cards in Your openings (round 74, ui/openings-catalog.js). A heading; it asks for nothing."},
  {"s": "in AI power harnessed", "c": "FRAGMENT", "why": "The line under a milestone's number on its opening screen and after the number on its gallery card (round 74, ui/openings-catalog.js): one sentence with the number, never shown alone."},
  {"s": "hours reclaimed for you last month", "c": "FRAGMENT", "why": "The line under a milestone's number on its opening screen and after the number on its gallery card (round 74, ui/openings-catalog.js): one sentence with the number, never shown alone."},
  {"s": "start of RichOS", "c": "FRAGMENT", "why": "The line under a milestone's number on its opening screen and after the number on its gallery card (round 74, ui/openings-catalog.js): one sentence with the number, never shown alone."},
  {"s": "with Rich, to the day", "c": "FRAGMENT", "why": "The line under a milestone's number on its opening screen and after the number on its gallery card (round 74, ui/openings-catalog.js): one sentence with the number, never shown alone."},
  {"s": "RichOS, updated and ready", "c": "FRAGMENT", "why": "The line under a milestone's number on its opening screen and after the number on its gallery card (round 74, ui/openings-catalog.js): one sentence with the number, never shown alone."},
  {"s": "3 months with Rich", "c": "FRAGMENT", "why": "The end of a material card's line in Your openings, after \"Your opening, remade after\" (ui/openings-page.js): how long with Rich earned that material."},
  {"s": "6 months with Rich", "c": "FRAGMENT", "why": "The end of a material card's line in Your openings, after \"Your opening, remade after\" (ui/openings-page.js): how long with Rich earned that material."},
  {"s": "1 year with Rich", "c": "FRAGMENT", "why": "The end of a material card's line in Your openings, after \"Your opening, remade after\" (ui/openings-page.js): how long with Rich earned that material."},
  {"s": "2 years with Rich", "c": "FRAGMENT", "why": "The end of a material card's line in Your openings, after \"Your opening, remade after\" (ui/openings-page.js): how long with Rich earned that material."},
  {"s": "3 years with Rich", "c": "FRAGMENT", "why": "The end of a material card's line in Your openings, after \"Your opening, remade after\" (ui/openings-page.js): how long with Rich earned that material."},
  {"s": "Bridle leather, the mark blocked in", "c": "NOT-RENDERED", "why": "A material entry's `name` field in ui/splash-materials.js. Like the library's own entries' names, nothing reads it: the opening built on the entry is called by its catalog name (\"Bridle Leather\"). It is there so a person opening the file can tell the five apart."},
  {"s": "Honed slate, the mark cut in and gilded", "c": "NOT-RENDERED", "why": "A material entry's `name` field in ui/splash-materials.js. Like the library's own entries' names, nothing reads it: the opening built on the entry is called by its catalog name (\"Bridle Leather\"). It is there so a person opening the file can tell the five apart."},
  {"s": "Blued steel, the mark inlaid in gold", "c": "NOT-RENDERED", "why": "A material entry's `name` field in ui/splash-materials.js. Like the library's own entries' names, nothing reads it: the opening built on the entry is called by its catalog name (\"Bridle Leather\"). It is there so a person opening the file can tell the five apart."},
  {"s": "Guilloché under midnight enamel", "c": "NOT-RENDERED", "why": "A material entry's `name` field in ui/splash-materials.js. Like the library's own entries' names, nothing reads it: the opening built on the entry is called by its catalog name (\"Bridle Leather\"). It is there so a person opening the file can tell the five apart."},
  {"s": "Oil and gold leaf, under a picture light", "c": "NOT-RENDERED", "why": "A material entry's `name` field in ui/splash-materials.js. Like the library's own entries' names, nothing reads it: the opening built on the entry is called by its catalog name (\"Bridle Leather\"). It is there so a person opening the file can tell the five apart."},
  {"s": "Back to RichOS", "c": "CONTROL", "why": "The way out of Your openings (ui/openings-page.js), beside Escape: a button's label."},
  {"s": "Make it my opening", "c": "CONTROL", "why": "A card's button in Your openings: RichOS starts with that opening from then on (`set_opening_pick`). On the card that already is his opening it reads \"Your opening\" and is off."},
  {"s": "The one I pick", "c": "CONTROL", "why": "One of the two ways RichOS starts, in Your openings: a radio button's label."},
  {"s": "One of mine, a different one each day", "c": "CONTROL", "why": "The other way RichOS starts (the CEO, 2026-11-14: \"yes\"): a radio button's label. The calendar picks among the openings that are his."},
  {"s": "Two quiet notes as the bar lands", "c": "CONTROL", "why": "The sound switch as Your openings shows it: a checkbox label, the same setting as the Settings row \"Play its sound\"."},
  {"s": "Your company on saved images", "c": "CONTROL", "why": "The label of the company field in Your openings."},
  {"s": "Adds your company name under ours in saved images. Leave it empty to omit it.", "c": "CONTROL", "why": "The description of the company field in Your openings specifies where the name appears and how to omit it."},
  {"s": "RichOS starts with", "c": "INFORMATIONAL", "why": "The label over the two ways to start in Your openings. A group's heading; the two radio buttons under it are the controls."},
  {"s": "Opens RichOS today", "c": "INFORMATIONAL", "why": "The tag on today's card in Your openings when RichOS starts with a different one each day. It says which; every card's Make it my opening is still there."},
  {"s": "It opens when Rich has earned it.", "c": "INFORMATIONAL", "why": "The line on a ladder's sealed tile in Your openings. By design it says nothing of what is behind it and there is nothing to press: he crosses the line by using RichOS."},
  {"s": "It opens with more time with Rich.", "c": "INFORMATIONAL", "why": "The same line on the materials' sealed tile: the next material comes with time."},
  {"s": "Every opening you have seen or earned,", "c": "FRAGMENT", "why": "The start of the sentence under Your openings' title, before the count (\"..., 13 so far. Play any of them...\")."},
  {"s": "so far. Play any of them or choose the one RichOS starts with.", "c": "FRAGMENT", "why": "The end of the sentence under Your openings' title, after the count. The cards it speaks of are beside it."},
  {"s": "Your opening, remade after", "c": "FRAGMENT", "why": "The start of a material card's line in Your openings, before how long with Rich earned it."},
  {"s": "is your opening now.", "c": "FRAGMENT", "why": "The end of what Your openings says after Make it my opening, after the opening's name."},
  {"s": "RichOS starts with one of yours, a different one each day.", "c": "INFORMATIONAL", "why": "What Your openings says after the second way to start is chosen: it confirms the choice."},
  {"s": "Preparing your opening…", "c": "INFORMATIONAL", "why": "Your openings shows progress while the selected launch video is made ready."},
  {"s": "The opening download could not be verified.", "c": "FRAGMENT", "why": "The verification detail in the gallery's download error. The selection controls remain available to retry or choose a different opening."},
  {"s": "The opening download was larger than expected.", "c": "FRAGMENT", "why": "The size detail in the gallery's download error. The selection controls remain available."},
  {"s": "This opening is unavailable in this build.", "c": "FRAGMENT", "why": "The availability detail in the gallery's download error. The gallery still offers other selections."},
  {"s": "the splash storage budget is full", "c": "FRAGMENT", "why": "The storage detail in the gallery's download error. The gallery still offers other selections."},
  {"s": "Saving the image…", "c": "INFORMATIONAL", "why": "What Your openings says while the shell draws a saved image (a second or two)."},
  {"s": "Saved to your Downloads folder as", "c": "FRAGMENT", "why": "The start of what Your openings says when a saved image is written, before the file's name."},
  {"s": "That could not be saved.", "c": "ACTIONABLE", "control": "#openings-page .opg-set input, #openings-page .opg-btn--mine", "fixture": null, "why": "A setting in Your openings (his pick, the sound, his company's line) the shell could not write. The page shows what is saved, and the control he pressed is still there to press again."},
  {"s": "The image could not be saved.", "c": "ACTIONABLE", "control": "#openings-page .opg-btn--save", "fixture": null, "why": "Save image failed (the shell's reason is in the app's log). The card's Save image button is enabled again beside the message."},
  {"s": "That opening could not be played.", "c": "ACTIONABLE", "control": "#openings-page .opg-btn--play", "fixture": null, "why": "Play found no entry to draw for a card (a catalog row whose base the library no longer has). The card's Play is still there; nothing else changed."},
  {"s": "That opening is not one of yours yet.", "c": "UNREACHABLE", "why": "The shell's refusal to pick or save an opening that has not been earned (main.rs `set_opening_pick`, `save_opening_image`). Your openings draws a card, and so a button, only for an opening that is his, so no press in the shipped UI sends one that is not."},
  {"s": "saving an image is built for macOS only", "c": "NOT-RENDERED", "why": "Why a saved image could not be drawn (splash_opening.rs `save_card`, main.rs `save_opening_image`): written to the app's log. The gallery shows \"The image could not be saved.\" with Save image still there. This one is the reason on a system that is not macOS."},
  {"s": "the hidden page drew {id}, not {entry_id}", "c": "NOT-RENDERED", "why": "Why a saved image could not be drawn (splash_opening.rs `save_card`, main.rs `save_opening_image`): written to the app's log. The gallery shows \"The image could not be saved.\" with Save image still there."},
  {"s": "WebKit drew no picture", "c": "NOT-RENDERED", "why": "The failed snapshot detail is recorded in the local app log. The gallery shows its Save Image error."},
  {"s": "the hold threw in the hidden page", "c": "NOT-RENDERED", "why": "The failed snapshot detail is recorded in the local app log. The gallery shows its Save Image error."},
  {"s": "the picture had no bitmap", "c": "NOT-RENDERED", "why": "The failed snapshot detail is recorded in the local app log. The gallery shows its Save Image error."},
  {"s": "the hidden page's opening was not ready in time", "c": "NOT-RENDERED", "why": "Why a saved image could not be drawn (splash_opening.rs `save_card`, main.rs `save_opening_image`): written to the app's log. The gallery shows \"The image could not be saved.\" with Save image still there."},
  {"s": "the Downloads folder {} could not be made ({e})", "c": "NOT-RENDERED", "why": "Why a saved image could not be drawn (main.rs `save_opening_image`): written to the app's log. The gallery shows \"The image could not be saved.\" with Save image still there."},
  {"s": "the picture could not be written to {}", "c": "NOT-RENDERED", "why": "Why a saved image could not be drawn (splash_opening.rs `save_card`, main.rs `save_opening_image`): written to the app's log. The gallery shows \"The image could not be saved.\" with Save image still there."},
  // ROUND 83 (CEO, 2026-11-16): the context meter (round 80) and Keep chat alive (rounds 81 to 83).
  {"s": "<p class=\"cc-title\">Context window in this chat</p><div class=\"cc-row\" data-i=\"0\"><span class=\"cc-who\">Rich, talking with you</span><span class=\"cc-fig\"></span></div><div class=\"cc-row\" data-i=\"1\"><span class=\"cc-who\">Rich, directing your team</span><span class=\"cc-fig\"></span></div><p class=\"cc-note\">Each number only grows as the chat goes on. If one ever drops by itself, the chat was compacted.</p>", "c": "FRAGMENT", "why": "Markup of the context meter's card (round 80, ui/context-meter.js), assigned to innerHTML: its title, the two rows named for Rich talking with you and Rich directing your team, whose figures are filled in from each session's own reading, and the note that a number dropping by itself means the chat was compacted. It states figures and asks for nothing; the meter itself is shown or hidden by the Context meter switch in Settings."},
  {"s": "Context window. Rich, talking with you:", "c": "FRAGMENT", "why": "The start of the context meter's accessible name (round 80, ui/context-meter.js), completed with each session's percent and tokens. A readout, never a control."},
  {"s": "Not read yet", "c": "INFORMATIONAL", "why": "The context meter's card for a side of the chat whose session has made no request the app has seen (ui/context-meter.js): the figure comes by itself with that session's next reply, and the readout says \"not read yet\" until then, never a made-up 0. Nothing for him to do."},
  {"s": "Shows how full Rich’s context window is at the top of each chat, for when he talks with you and when he directs your team.", "c": "INFORMATIONAL", "why": "The one line under the Context meter switch in Settings (round 80). It says what the switch shows and requests no action."},
  {"s": "The context meter setting could not be saved.", "c": "ACTIONABLE", "control": "#set-ctxmeter", "fixture": "context-meter-refused", "why": "A failed write of the context meter's display choice puts the switch back and says so; the same enabled switch in Settings tries again."},
  {"s": "<label class=\"srch-check kca-check\" for=\"kca-box\"><input type=\"checkbox\" id=\"kca-box\" aria-describedby=\"kca-tip\" /><span class=\"kca-word\"><span class=\"kca-said\">Keep chat alive</span><span class=\"kca-hold\" aria-hidden=\"true\">Keep chat alive</span></span></label><span class=\"cx-info-wrap kca-info-wrap\" id=\"kca-info-wrap\"><button class=\"cx-info kca-info\" id=\"kca-info\" type=\"button\" aria-label=\"About Keep chat alive\" aria-describedby=\"kca-tip\" aria-expanded=\"false\">", "c": "FRAGMENT", "why": "Markup of Keep chat alive in a chat's header (rounds 81 to 83, ui/keep-alive.js), assigned to innerHTML: the checkbox with its label and the info button named About Keep chat alive. The checkbox is the control itself."},
  {"s": "</button></span><div class=\"cx-tip kca-tip\" id=\"kca-tip\" role=\"tooltip\" hidden><p class=\"kca-tip-head\">Keep chat alive</p><p class=\"cx-p\">Keeps this chat ready while you’re away. Come back hours later (or the next morning) and Rich answers right away.</p><div class=\"cx-aware\"><p><strong>It saves some of your Claude Code quota.</strong> Picking up a ready chat costs less than reading the whole chat again. <strong>Meant for long chats you’ll come back to within about a day.</strong> Keeping a chat ready costs a little every hour. If you stay away longer than a day and a half when RichOS is on Opus (or 3 days when it’s on Fable), it costs more than it saves.</p><p class=\"cx-unseen\"><strong>Only while your Mac is on.</strong> A Mac that stays on keeps the chat ready all night. A closed laptop is asleep, so nothing runs.</p></div></div>", "c": "FRAGMENT", "why": "Markup of the words Keep chat alive's info icon shows (round 83, ui/keep-alive.js), assigned to innerHTML: what a checked box does, that it saves Claude Code quota and for which chats it pays, and that it works only while the Mac is on. It explains the checkbox beside it, which is the control; it asks for nothing."},
  {"s": "That could not be saved, so Keep chat alive is as it was.", "c": "ACTIONABLE", "control": "#kca-box", "fixture": "keep-alive-refused", "why": "A failed save of a chat's Keep chat alive choice puts the box back and says so; the same enabled checkbox in the chat's header tries again."},
  {"s": "missing waiting conditions", "c": "NOT-RENDERED", "why": "peer_messages.rs returns this to the local waiting-work diagnostic when the engine omits the conditions list. The app log records the error and the work remains pending."},
  {"s": "missing waiting-work capabilities", "c": "NOT-RENDERED", "why": "peer_messages.rs reconcile_waiting returns this when the engine's hello answer has no commands list. reconcile_until_closed writes it to the app log as \"waiting-work evidence unavailable\" and retries; it never reaches the window."},
  {"s": "missing pending replies", "c": "NOT-RENDERED", "why": "peer_messages.rs reconcile_waiting returns this when the engine's pending-replies answer has no items list. reconcile_until_closed writes it to the app log as \"waiting-work evidence unavailable\" and retries; it never reaches the window."},
  {"s": "ECS reply remains owed: {error}", "c": "NOT-RENDERED", "why": "peer_messages.rs reconcile_waiting keeps this as the waiting-work diagnostic when recording a delivered reply fails. reconcile_until_closed writes it to the app log and retries; it never reaches the window."},
  {"s": "waiting work {id} could not be read: {error}", "c": "NOT-RENDERED", "why": "peer_messages.rs reconcile_waiting keeps this as the waiting-work diagnostic when a waiting item's condition cannot be read. reconcile_until_closed writes it to the app log, the item stays waiting, and the next pass retries; it never reaches the window."},
  {"s": "could not read the waiting-work wakeup: {error}", "c": "NOT-RENDERED", "why": "peer_messages.rs waiting_revision returns this when the wakeup file's metadata cannot be read. reconcile_until_closed writes it to the app log and retries; it never reaches the window."},
  {"s": "pending (verification in progress)", "c": "NOT-RENDERED", "why": "launch_timing.rs marks the engine check as still running in the launch timing line, written only to stderr and ~/Library/Logs/RichOS/launch.log for the launch-speed gate. It never reaches the window."},
  // Fable quota settings, account details and conversation markers.
  {"s":"Automatic model switching is off.","c":"INFORMATIONAL","why":"Marks the switch back after a user changed the setting."},
  {"s":"Automatic model switching was turned off.","c":"INFORMATIONAL","why":"Lists the reason the temporary model stopped in account history."},
  {"s":"Back on Fable. Your Fable quota has reset.","c":"INFORMATIONAL","why":"Marks when the account’s Fable window opened again."},
  {"s":"Back on Fable. There’s still quota left.","c":"INFORMATIONAL","why":"Marks the automatic return after an actual reading shows Fable room."},
  {"s":"Could not save the Fable switch.","c":"ACTIONABLE","control":"#fable-switch","fixture":null,"why":"The switch stays available to retry the change."},
  {"s":"Everyone is back on <b>Fable</b>.","c":"INFORMATIONAL","why":"Reports the recent return to Fable."},
  {"s":"Everyone is back on <b>Fable</b>. There’s still quota left.","c":"INFORMATIONAL","why":"Records the return to Fable in account history."},
  {"s":"Fable is almost used up and there’s room left in your weekly quota. Back on Fable","c":"FRAGMENT","why":"The account banner appends the confirmed period’s reset time."},
  {"s":"Fable is almost used up. Back on Fable","c":"FRAGMENT","why":"The quota panel appends the scheduled reset time."},
  {"s":"Fable quota switching is off.","c":"INFORMATIONAL","why":"Reports the state next to the Fable quota reading."},
  {"s":"Fable quota switching is on.","c":"INFORMATIONAL","why":"Reports the state next to the Fable quota reading."},
  {"s":"Now on Opus. Fable is almost used up. Back on Fable","c":"FRAGMENT","why":"The conversation marker appends the scheduled reset time."},
  {"s":"On Opus since","c":"FRAGMENT","why":"The recent change entry appends the start time."},
  {"s":"On Opus for now","c":"INFORMATIONAL","why":"Reports a temporary model on the account badge."},
  {"s":"On Opus while Fable usage is checked","c":"INFORMATIONAL","why":"The composer reports a switch based on the estimate."},
  {"s":"On Opus while moving accounts","c":"INFORMATIONAL","why":"The composer reports temporary fallback on the account being left."},
  {"s":"On Opus while Fable usage is checked.","c":"INFORMATIONAL","why":"The conversation marker reports a switch based on the estimate."},
  {"s":"On Opus until","c":"FRAGMENT","why":"The composer appends the scheduled reset time."},
  {"s":"Rich and the team are working on this account, on Opus for now.","c":"INFORMATIONAL","why":"Reports the active account and its temporary model."},
  {"s":"Rich is on Opus until","c":"FRAGMENT","why":"The model Settings line appends the scheduled reset time."},
  {"s":"Rich is on Opus while Fable usage is checked.","c":"INFORMATIONAL","why":"Model Settings reports a switch based on the estimate."},
  {"s":"Rich is on Opus while moving accounts.","c":"INFORMATIONAL","why":"Model Settings reports fallback while the account move is under way."},
  {"s":"Rich switched everyone to <b>Opus</b>.","c":"INFORMATIONAL","why":"Records the switch in recent account activity."},
  {"s":"Rich switches to Opus when Fable is almost used up and there’s room in your weekly quota.","c":"INFORMATIONAL","why":"Describes the behavior of the switch shown in the same row."},
  {"s":"Switch everyone to Opus","c":"INFORMATIONAL","why":"Names the fallback option governed by the Settings switch."},
  {"s":"The team is on Opus while Fable usage is checked.","c":"INFORMATIONAL","why":"The accounts and quota sheets report a switch based on the estimate."},
  {"s":"The team can keep working on Opus while the account move finishes.","c":"INFORMATIONAL","why":"The accounts and quota sheets report the temporary fallback on the account being left."},
  {"s":"Use Opus while there’s room in your weekly quota. Everyone goes back to Fable when it resets.","c":"INFORMATIONAL","why":"Describes the chosen fallback and its automatic return."},
  {"s":"Using , on Opus for now","c":"FRAGMENT","why":"The account banner interpolates the account name."},
  {"s":", on Opus until","c":"FRAGMENT","why":"The composer joins the account name with its expected Fable reset."},
  {"s":", on Opus. Back on Fable","c":"FRAGMENT","why":"The account move marker joins the account name and its Fable reset."},
  {"s":"Add an account","c":"CONTROL","why":"Opens the existing Claude accounts form on the add step."},
  {"s":"Fable is almost used up on every account. This account’s Fable limit resets first. Back on Fable","c":"FRAGMENT","why":"The account banner appends the expected reset time."},
  {"s":"Fable was almost used up on every account. This account’s Fable limit was the first to reset.","c":"INFORMATIONAL","why":"Explains why work returned to the account in use."},
  {"s":"Rich switched to , on Opus until its Fable limit resets.","c":"FRAGMENT","why":"The recent change row interpolates the account in use."},
  {"s":"Rich switched to and stayed on Fable.","c":"FRAGMENT","why":"The recent change row interpolates the account in use."},
  {"s":"Rich uses another Claude account on Fable first. Once Fable is almost used up everywhere, the team uses Opus on the account whose Fable resets soonest.","c":"INFORMATIONAL","why":"The quota sheet explains the selected behavior beside its Settings button."},
  {"s":"Stay on Fable on another account. When all Fable quota is used up, go back to the account whose Fable resets soonest and use Opus there until it resets.","c":"INFORMATIONAL","why":"Describes what selecting the adjacent account option does."},
  {"s":"Use another Claude account first","c":"CONTROL","why":"Selects account-first Fable switching when two Claude accounts are connected."},
  {"s":"Using , on Fable","c":"FRAGMENT","why":"The Settings row interpolates the account where the team stayed on Fable."},
  {"s":"You have one Claude account connected. Add a second one to use this.","c":"ACTIONABLE","control":"#fable-add-account","fixture":null,"why":"The same Settings block opens the existing add-account step."},
  {"s":"is nearly out of Fable. Rich and the team are still on Fable on .","c":"FRAGMENT","why":"The account banner interpolates both account names."},
  {"s":"when Fable was almost used up on every account","c":"FRAGMENT","why":"The quota sheet appends the reason for returning on Opus."},
  {"s":"when its Fable limit was almost used up","c":"FRAGMENT","why":"The quota sheet appends the reason for a move that keeps Fable."},
  {"s":"When Fable is almost used up","c":"INFORMATIONAL","why":"Names the Fable setting."},
  {"s":"<div class=\"acc-banner\" role=\"status\"><span class=\"acc-banner-icon\"></span> <div class=\"acc-banner-main\"><p class=\"acc-banner-head\">Rich switched everyone to Opus</p> <p class=\"acc-banner-body\"></p></div></div>","c":"NOT-RENDERED","why":"The account banner scaffold gets the reason from the active fallback period."},
  {"s":"<div class=\"acc-how-sec\"><p class=\"acc-how-h\">When Fable is almost used up</p> <p class=\"acc-how-p\"></p> <button class=\"acc-btn acc-btn-quiet\" type=\"button\" data-act=\"fable-settings\">Change in Settings</button></div>","c":"INFORMATIONAL","why":"Explains the fallback next to its Settings link."},

  // Rich’s profile sidebar and its support context.
  {"s":", first-launch date ,","c":"FRAGMENT","why":"Bust a bug reports whether the profile rendered a date."},
  {"s":"<div class=\"rich-profile-inner\"> <header class=\"op-head rich-profile-head\"> <span class=\"op-eyebrow\">Profile</span> <button class=\"op-close\" type=\"button\" aria-label=\"Close Rich's profile\" title=\"Close (Esc)\"> <svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" aria-hidden=\"true\"><path d=\"M18 6 6 18m0-12 12 12\"/></svg> </button> </header> <div class=\"rich-profile-body\"> <div class=\"rich-profile-portrait\"><img class=\"rich-profile-photo\" src=\"\" alt=\"Rich Hand\"></div> <div class=\"rich-profile-id\"> <h2 id=\"rich-profile-name\" class=\"rich-profile-name\">Rich Hand</h2> <p class=\"rich-profile-title\">Your AI Chief of Staff &amp; Business Operations Lead</p> <p class=\"rich-profile-status\"><span class=\"rich-profile-dot\" aria-hidden=\"true\"></span>Here now · answers at once</p> </div> <div class=\"rich-profile-actions\"> <button class=\"rich-profile-btn rich-profile-btn--primary\" type=\"button\" data-action=\"message\"><svg class=\"rich-profile-btn-icon\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z\"/></svg>Message Rich</button> <button class=\"rich-profile-btn\" type=\"button\" data-action=\"talk\">Talk to Rich</button> </div> <h3 class=\"rich-profile-section\">About</h3> <p class=\"rich-profile-about\">I help you realize your strategic vision. Together with my twin brother Stu I manage a team of specialist AI teammates to get things done. So, I come back to you only when something needs you.</p> <h3 class=\"rich-profile-section\" data-now-heading hidden>Right now</h3> <ul class=\"rich-profile-now\" hidden></ul> <h3 class=\"rich-profile-section\">Details</h3> <dl class=\"rich-profile-facts\"> <div class=\"rich-profile-fact\"><dt>Works with</dt><dd>Stu (who takes the longer jobs) and the team</dd></div> <div class=\"rich-profile-fact\"><dt>Thinks with</dt><dd data-model></dd></div> <div class=\"rich-profile-fact\"><dt>Reach him</dt><dd>Here by text, by voice or on your phone</dd></div> <div class=\"rich-profile-fact\" data-since hidden><dt>With you since</dt><dd></dd></div> </dl> </div> </div>","c":"FRAGMENT","why":"Composite markup includes Rich’s identity, profile details and conversation controls covered by the profile suite."},
  {"s":"Rich Hand: open his profile","c":"CONTROL","why":"Accessible name of Rich’s profile button beside his messages and in setup."},
  {"s":"Stopped, waiting for your word","c":"INFORMATIONAL","why":"Identifies a stopped conversation linked from the profile."},
  {"s":"Stu is on it for me","c":"INFORMATIONAL","why":"Identifies ongoing work in a conversation linked from the profile."},
  {"s":"current chats shown","c":"FRAGMENT","why":"Bust a bug records the presence of the profile’s chat list."},
  {"s":"no current chats shown","c":"FRAGMENT","why":"Bust a bug records when the profile had no current chats to show."},
  {"s":"over the conversation","c":"FRAGMENT","why":"Bust a bug describes the profile’s overlay layout."},
  {"s":"the Rich profile sidebar","c":"INFORMATIONAL","why":"Names the surface where Bust a bug was opened."},
  // My RichOS (round 109): the square under My Mac, its card and its Tokens and Memory details.
  {"s": "Memory, all RichOS apps: measuring. Open the details", "c": "CONTROL", "why": "The accessible name of the card's memory half (ui/richos-monitor.js) while no memory reading exists yet; the button opens the details. Nothing to do: the first reading arrives on its own."},
  {"s": "Memory, all RichOS apps: unavailable. Open the details", "c": "CONTROL", "why": "The accessible name of the card's memory half (ui/richos-monitor.js) when the first memory reading failed; the button opens the details, which say RichOS can't read the apps' memory right now. Nothing the user can do; the reader tries again every two seconds."},
  {"s": ", last 15 minutes", "c": "CONTROL", "why": "Part of the card's token half's accessible name (round 109, ui/richos-monitor.js)."},
  {"s": ", when My RichOS was turned on.", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "-128.png\" alt=\"\" />", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "15 minutes ago", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "2 minutes ago", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "24 hours ago", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "</b> over this stretch.", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "</b></dd></div><div><dt>Share of this Mac</dt><dd><b>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "</div><p class=\"rom-read\" data-s=\"m-read\"></p><div class=\"rom-plot\"><canvas data-s=\"m-graph\" aria-hidden=\"true\"></canvas></div><div class=\"res-axis\" aria-hidden=\"true\"><span data-s=\"m-from\"></span><span>Now</span></div></div><div class=\"rom-block\"><h3>Each app</h3><div class=\"rom-apptable\" data-s=\"m-apps\"></div></div><p class=\"rom-fine\">Read every two seconds while My RichOS is on. Each graph is redrawn once per reading and nothing is animated, so watching costs next to nothing.</p></div></div>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "</div><p class=\"rom-read\" data-s=\"t-read\"></p><div class=\"rom-plot\"><canvas data-s=\"t-graph\" aria-hidden=\"true\"></canvas></div><div class=\"res-axis\" aria-hidden=\"true\"><span data-s=\"t-from\"></span><span>Now</span></div></div><div class=\"rom-cols\"><div class=\"rom-block\"><h3 data-s=\"t-where-title\"></h3><div class=\"rom-where\" data-s=\"t-where\"></div></div><div class=\"rom-block\"><h3>By model</h3><div class=\"rom-split\" data-s=\"t-models\"></div><h3 class=\"rom-h3-gap\">By kind</h3><div class=\"rom-split\" data-s=\"t-kinds\"></div></div></div></div><div class=\"rom-pane\" data-pane=\"memory\" role=\"tabpanel\"><div class=\"rom-top\"><div class=\"rom-big\"><b data-s=\"m-big\"></b><p data-s=\"m-line\"></p></div><dl class=\"rom-ledger\" data-s=\"m-ledger\"></dl></div><div class=\"rom-block\"><div class=\"rom-block-head\"><h3>Memory, all RichOS apps</h3>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "</span><canvas class=\"rom-graph\" data-k=\"tok-graph\" aria-hidden=\"true\"></canvas><span class=\"res-axis\" aria-hidden=\"true\"><span>15 minutes ago</span><span>Now</span></span><span class=\"rom-win\" data-k=\"wins\"></span></button><button type=\"button\" class=\"rom-sec\" data-go=\"memory\" aria-label=\"Memory, open the details\"><span class=\"rom-sec-head\"><span class=\"rom-mem-title\">Memory<i>all RichOS apps</i></span><b class=\"rom-mem-now\" data-k=\"mem-now\"></b>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "</span><span class=\"rom-mem-avg\"><canvas class=\"rom-spark\" data-k=\"mem-spark\" aria-hidden=\"true\"></canvas><span>2-minute average</span><b data-k=\"mem-avg\"></b></span><span class=\"rom-apps\" data-k=\"apps\"></span></button><div class=\"res-foot\"><span data-k=\"age\"></span><span>Click a part for details</span></div>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<button type=\"button\" role=\"radio\" data-v=\"", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<div class=\"rom-app-head\"><span>App</span><span>Last 2 minutes</span><span>Now</span><span>Average</span><span>Highest</span></div>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<div class=\"rom-app-row\" data-app=\"", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<header class=\"rom-sh-head\"><h2 id=\"rom-sheet-title\">My RichOS</h2><span class=\"rom-chip\" data-s=\"chip\"></span><span class=\"rom-tabs\" role=\"tablist\" aria-label=\"My RichOS details\"><button type=\"button\" role=\"tab\" data-tab=\"tokens\">Tokens</button><button type=\"button\" role=\"tab\" data-tab=\"memory\">Memory</button></span><button type=\"button\" class=\"rom-close\" id=\"rom-close\" aria-label=\"Close\"><svg viewBox=\"0 0 14 14\" aria-hidden=\"true\"><path d=\"M2 2l10 10M12 2 2 12\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"/></svg></button></header><div class=\"rom-sh-body\"><div class=\"rom-pane\" data-pane=\"tokens\" role=\"tabpanel\"><div class=\"rom-top\"><div class=\"rom-big\"><b data-s=\"t-big\"></b><span data-s=\"t-big-unit\"></span><p data-s=\"t-line\"></p></div><dl class=\"rom-ledger\" data-s=\"t-ledger\"></dl></div><div class=\"rom-block\"><div class=\"rom-block-head\"><h3>Tokens used</h3>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<img class=\"rom-ico\" src=\"assets/app-icons/", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<p class=\"rom-none\">Nothing to split.</p>", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<p class=\"rom-none\">Nothing was used in", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "<span class=\"rom-seg\" role=\"radiogroup\" aria-label=\"", "c": "FRAGMENT", "why": "Markup or a piece of a sentence of My RichOS's square, card or details (round 109, ui/richos-monitor.js), assigned to innerHTML or completed with figures. It shows readings and asks for nothing; the monitor is shown or hidden by the Show My RichOS switch in Settings."},
  {"s": "All RichOS apps together.", "c": "FRAGMENT", "why": "The start of the Memory details' line (round 109, ui/richos-monitor.js), completed with how many apps are open."},
  {"s": "In your browser", "c": "INFORMATIONAL", "why": "RichPass's memory row (round 109, ui/richos-monitor.js): RichPass is a document in his browser, whose memory RichOS does not read. A readout."},
  {"s": "Last 15 minutes", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "Last 5 minutes", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "Last used a minute ago", "c": "INFORMATIONAL", "why": "The card's foot and the Tokens details when the last request was about a minute ago (round 109, ui/richos-monitor.js). A readout."},
  {"s": "Memory, all RichOS apps:", "c": "CONTROL", "why": "The start of the card's memory half's accessible name (round 109, ui/richos-monitor.js), completed with its figures: the button that opens the Memory details."},
  {"s": "My RichOS: idle, no tokens being used", "c": "CONTROL", "why": "The rail square's accessible name while no tokens are being used (round 109, ui/richos-monitor.js): the square is the control that opens the card."},
  {"s": "My RichOS: using tokens,", "c": "CONTROL", "why": "The start of the rail square's accessible name while tokens are being used (round 109, ui/richos-monitor.js), completed with the last minute's tokens: the square is the control that opens the card."},
  {"s": "No reading yet.", "c": "INFORMATIONAL", "why": "The Memory details before the first memory reading of the stretch on screen (round 109, ui/richos-monitor.js); one comes every two seconds by itself."},
  {"s": "Not recorded: My RichOS was off then.", "c": "INFORMATIONAL", "why": "Pointing at a stretch of a My RichOS graph from before it was turned on, or before the app last started with it on (round 109, ui/richos-monitor.js; the handover review at cbb69f6ab): it was never counted, which is not the same as nothing used. A readout of what was measured."},
  {"s": "No tokens are being used right now.", "c": "INFORMATIONAL", "why": "The Tokens details' line when no request landed in the last ten seconds (round 109, ui/richos-monitor.js), followed by when tokens were last used. A readout."},
  {"s": "Not used yet", "c": "INFORMATIONAL", "why": "When no token has been counted since My RichOS was turned on (round 109, ui/richos-monitor.js). A readout."},
  {"s": "Outside a chat", "c": "INFORMATIONAL", "why": "Where tokens went when a lease belongs to no chat (round 109, ui/richos-monitor.js). A readout."},
  {"s": "Point at the graph for any moment.", "c": "FRAGMENT", "why": "The end of a graph's summary line (round 109, ui/richos-monitor.js): pointing at the graph reads any moment of it. A hint, never a state."},
  {"s": "Puts a live monitor on the navigation rail, under My Mac: whether tokens are being used right now and how fast and how much memory the RichOS apps are using.", "c": "INFORMATIONAL", "why": "The line under the Show My RichOS switch (round 109, ui/settings-button.js), saying what the switch beside it shows. It describes; the switch is the control."},
  {"s": "RichOS can't read the apps' memory right now.", "c": "INFORMATIONAL", "why": "The Memory details when the per-app memory reading failed (round 109, ui/richos-monitor.js): the next reading, two seconds later, is taken by itself. Nothing for him to do."},
  {"s": "Show My RichOS", "c": "CONTROL", "why": "The name of My RichOS's switch in Settings (round 109, ui/settings-button.js): the control that turns the monitor on and off."},
  {"s": "Stretch of time", "c": "CONTROL", "why": "The accessible name of the details' 15 minutes / 1 hour / 24 hours choices (round 109, ui/richos-monitor.js)."},
  {"s": "The My RichOS setting could not be saved.", "c": "ACTIONABLE", "control": "#set-richosmon", "fixture": "richos-monitor-refused", "why": "A failed write of the Show My RichOS switch puts the switch back and says so; the same enabled switch in Settings tries again."},
  {"s": "Tokens are being used right now.", "c": "INFORMATIONAL", "why": "The Tokens details' line while a request landed in the last ten seconds (round 109, ui/richos-monitor.js). A readout."},
  {"s": "Where they went,", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "in the last minute", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "in the last minute, stopped now", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "now, 2-minute average", "c": "CONTROL", "why": "Part of the card's memory half's accessible name (round 109, ui/richos-monitor.js)."},
  {"s": "the last 15 minutes", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "the last 24 hours", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "the last hour", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "tokens a minute", "c": "FRAGMENT", "why": "A label or piece of a sentence of My RichOS's card or details (round 109, ui/richos-monitor.js) (a stretch of time, a unit, a heading) composed with figures. A readout."},
  {"s": "tokens a minute. Last minute", "c": "CONTROL", "why": "Part of the card's token half's accessible name (round 109, ui/richos-monitor.js): the button that opens the Tokens details, its figures in its name."},
  {"s": "used, last 5 minutes", "c": "CONTROL", "why": "Part of the card's token half's accessible name (round 109, ui/richos-monitor.js)."},
  {"s": "No tax applies.", "c": "INFORMATIONAL", "why": "Tax treatment stated in the review and the copy, beside the confirmation checkbox."},
  {"s": "Tax shown as a line item.", "c": "INFORMATIONAL", "why": "Tax treatment stated in the review and the copy, beside the confirmation checkbox."},
  // RichBrief. The meeting-notes and meeting-panel suites operate these controls in both themes.
  {"s": "<span class=\"fl-rec-time\" id=\"flTime\">0:00</span><button type=\"button\" class=\"desk-btn desk-btn--primary fl-ask\" data-act=\"ask\" aria-expanded=\"false\">Ask Rich</button>", "c": "FRAGMENT", "why": "Recording panel markup around the clock and confirmation buttons."},
  {"s": "Already selected. Ask Rich directly for another check.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "Cancel the current draft check before choosing another.", "c": "ACTIONABLE", "why": "Cancel check disarms the selected draft or event in the conversation.", "control": "#meeting-checks .rb-selection button", "fixture": null},
  {"s": "Check before this event", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Check interrupted. Ask Rich directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "Check once about ten minutes before this occurrence. Pausing meeting prompts silences the check.", "c": "ACTIONABLE", "why": "Choose an occurrence or confirm the specific selection in the proposal card.", "control": ".rb-card button", "fixture": null},
  {"s": "Check this copy during this recording. Nothing will be changed or sent.", "c": "ACTIONABLE", "why": "Choose an occurrence or confirm the specific selection in the proposal card.", "control": ".rb-card button", "fixture": null},
  {"s": "Check this draft", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Checking the invitation. If interrupted, ask directly.", "c": "ACTIONABLE", "why": "The selected invitation can be canceled while the check runs.", "control": "#meeting-checks .rb-selection button", "fixture": null},
  {"s": "Checking the recorded interval…", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Choose just one draft.", "c": "ACTIONABLE", "why": "The draft or invitation proposal stays in the conversation for a fresh selection.", "control": ".rb-card button", "fixture": null},
  {"s": "Choose the calendar occurrence", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Choose the draft to check", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Choose which dates to change. The original, its recipients and its schedule stay under your control.", "c": "ACTIONABLE", "why": "The occurrence checkboxes select individual edits in the review.", "control": ".rb-review input", "fixture": null},
  {"s": "Copied without the source notes. Review and send in your mail app.", "c": "INFORMATIONAL", "why": "Clipboard receipt. Pasting, scheduling and sending happen in the external editor or mail app."},
  {"s": "Copied. Paste into the original and check the schedule and recipients.", "c": "INFORMATIONAL", "why": "Clipboard receipt. Pasting, scheduling and sending happen in the external editor or mail app."},
  {"s": "Copy corrected text", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Draft a quote for my review before “", "c": "FRAGMENT", "why": "Part of the editable quote request inserted into the composer."},
  {"s": "Draft for your review", "c": "INFORMATIONAL", "why": "Heading or subtitle identifying the document or its evidence in Output."},
  {"s": "Earlier meeting checks", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Finish your current message first.", "c": "ACTIONABLE", "why": "Finish or clear the text already in the composer before inserting a request.", "control": "#input", "fixture": null},
  {"s": "For your review", "c": "INFORMATIONAL", "why": "Heading or subtitle identifying the document or its evidence in Output."},
  {"s": "I can’t confirm a job for this request yet. Check its status before asking again.", "c": "ACTIONABLE", "why": "Ask for current work status in the same conversation before submitting another job.", "control": "#input", "fixture": null},
  {"s": "I checked the recipient, prices, tax and terms against these sources.", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "I checked the notes from {} linked calls. Other calls may be missing. I did not check mail, attachments or CRM records.", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "I couldn’t add it to Output.", "c": "ACTIONABLE", "why": "The review stays open with its copy or saved-file controls when attachment or opening fails.", "control": ".rb-actions button", "fixture": null},
  {"s": "I couldn’t add the file to the conversation.", "c": "ACTIONABLE", "why": "The review stays open with its copy or saved-file controls when attachment or opening fails.", "control": ".rb-actions button", "fixture": null},
  {"s": "I couldn’t verify coverage. Parts of the discussion may be missing.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "I couldn’t verify this check. Ask Rich directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "I read this whole interval.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Invitation changed. Ask directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "Keep Rich off shared screens.", "c": "INFORMATIONAL", "why": "Privacy reminder. Screen sharing is controlled by the separate call application."},
  {"s": "Limited to the last 15 minutes.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Live excerpt · Source unverified", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Live text can still change.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Make a little room beside the call or leave full screen, then press Ask Rich again.", "c": "ACTIONABLE", "why": "Ask Rich stays on the recording panel for retry after arranging the call or reopening the company chat.", "control": "[data-act=\"ask\"]", "fixture": null},
  {"s": "Matched the saved excerpt at", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "No new check selected.", "c": "ACTIONABLE", "why": "The draft or invitation proposal stays in the conversation for a fresh selection.", "control": ".rb-card button", "fixture": null},
  {"s": "No verified upcoming invitations. Ask Rich to check the meeting record directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "Open RichOS and try again.", "c": "ACTIONABLE", "why": "Ask Rich stays on the recording panel for retry after arranging the call or reopening the company chat.", "control": "[data-act=\"ask\"]", "fixture": null},
  {"s": "Open saved copy", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Ask Rich to check the calendar again.", "c": "ACTIONABLE", "why": "If the review no longer matches this conversation the composer is available to request a fresh check.", "control": "#input", "fixture": null},
  {"s": "Open the original company conversation to review this.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "Open the original conversation first.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "Playback available after recording.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Quote incomplete. Ask Rich to verify the recipient, prices, tax and total before sharing.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "Recording ended. Ask directly to check the final notes.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "The source changed. Reopen the conversation to check the quote.", "c": "INFORMATIONAL", "why": "The current clip no longer matches the visible evidence. Playback remains unavailable on this card."},
  {"s": "Recording unavailable. The quote is still here.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Reopen this conversation to play the source.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "Return to the original conversation.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "Review latest version", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Review the corrected copy", "c": "INFORMATIONAL", "why": "Heading or subtitle identifying the document or its evidence in Output."},
  {"s": "RichBrief has a finding.", "c": "ACTIONABLE", "why": "Review finding opens the private details. The panel also offers Dismiss.", "control": "[data-act=\"review\"], #meeting-checks .rb-selection button", "fixture": null},
  {"s": "Save corrected copy", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Saved a separate draft at", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "Saved separately at", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "Selected for this recording. You can cancel below.", "c": "ACTIONABLE", "why": "Cancel check disarms the selected draft or event in the conversation.", "control": "#meeting-checks .rb-selection button", "fixture": null},
  {"s": "Selected. You can cancel below.", "c": "ACTIONABLE", "why": "Cancel check disarms the selected draft or event in the conversation.", "control": "#meeting-checks .rb-selection button", "fixture": null},
  {"s": "Selected. You can cancel here.", "c": "ACTIONABLE", "why": "Cancel check disarms the selected draft or event in the conversation.", "control": "#meeting-checks .rb-selection button", "fixture": null},
  {"s": "Separate copy saved at", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "Show or hide the words at", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Show saved copy", "c": "CONTROL", "why": "Label or accessible name of a selection, disclosure or Output review control. The meeting suites exercise these surfaces."},
  {"s": "Sources for your review", "c": "INFORMATIONAL", "why": "Heading or subtitle identifying the document or its evidence in Output."},
  {"s": "Speaker not identified", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Start recording in this conversation first.", "c": "ACTIONABLE", "why": "Retry the draft picker here after starting the recording.", "control": ".rb-card button", "fixture": null},
  {"s": "decide decided decision settled agreed confirmed final instead replace replaces moved moving changed rescheduled postponed", "c": "NOT-RENDERED", "why": "Internal word list for matching a possible meeting decision. No view displays it."},
  {"s": "Approximate playback. Up to 30 seconds from the transcript time.", "c": "INFORMATIONAL", "why": "Describes the legacy clip duration alongside the playback button."},
  {"s": "· Elapsed across recordings ·", "c": "FRAGMENT", "why": "Separates the meeting name from the elapsed interval on a rejoined call."},
  {"s": "That recording has changed.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "The copy exceeds 64 KB. Review the changes manually.", "c": "ACTIONABLE", "why": "Reduce the selected replacements in the review or edit the original separately.", "control": ".rb-review input", "fixture": null},
  {"s": "The draft changed. Review the latest version before copying or saving.", "c": "ACTIONABLE", "why": "Review latest version reloads the source and proposes changes against the current text.", "control": ".rb-actions button", "fixture": null},
  {"s": "The draft changed. Review this version.", "c": "ACTIONABLE", "why": "The occurrence checkboxes select individual edits in the review.", "control": ".rb-review input", "fixture": null},
  {"s": "The draft changed. Select its latest revision for a fresh review.", "c": "ACTIONABLE", "why": "The draft or invitation proposal stays in the conversation for a fresh selection.", "control": ".rb-card button", "fixture": null},
  {"s": "The line items add up. Check the sources and recipient before copying. Nothing has been sent.", "c": "ACTIONABLE", "why": "Confirm the sources and recipient in the review before copying or saving.", "control": ".rb-review input", "fixture": null},
  {"s": "The meeting chat could not open. Try Ask Rich again.", "c": "ACTIONABLE", "why": "Ask Rich stays on the recording panel for retry after arranging the call or reopening the company chat.", "control": "[data-act=\"ask\"]", "fixture": null},
  {"s": "The meeting record is incomplete.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "The old date is no longer in this draft. Nothing was saved.", "c": "ACTIONABLE", "why": "The draft or invitation proposal stays in the conversation for a fresh selection.", "control": ".rb-card button", "fixture": null},
  {"s": "The request starts before this recording.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "Could not copy the text. Save a separate copy instead.", "c": "ACTIONABLE", "why": "A failed native pasteboard write leaves Save corrected copy available in the same review.", "control": ".rb-actions .desk-btn--confirm", "fixture": null},
  {"s": "The saved file is unavailable in this conversation. Check its location.", "c": "ACTIONABLE", "why": "The review stays open with its copy or saved-file controls when attachment or opening fails.", "control": ".rb-actions button", "fixture": null},
  {"s": "This conversation is unavailable.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "This covers only the rejoined segment.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "This finding is no longer current. Ask directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "This passage is outside the available recording.", "c": "INFORMATIONAL", "why": "Reports coverage, attribution or playback availability. A missing source cannot be recovered from this passage."},
  {"s": "This recording cannot start another check. Ask Rich directly.", "c": "ACTIONABLE", "why": "The company composer remains available to ask directly or clarify the evidence.", "control": "#input", "fixture": null},
  {"s": "This recording has no active company conversation. Open RichOS to choose a chat.", "c": "ACTIONABLE", "why": "Ask Rich stays on the recording panel for retry after arranging the call or reopening the company chat.", "control": "[data-act=\"ask\"]", "fixture": null},
  {"s": "This selection changed. Review it again in its original conversation.", "c": "ACTIONABLE", "why": "Use Chats to return to the conversation that owns this source.", "control": "#nr-chats", "fixture": null},
  {"s": "Which event should I check for this company?", "c": "ACTIONABLE", "why": "Choose an occurrence or confirm the specific selection in the proposal card.", "control": ".rb-card button", "fixture": null},
  {"s": "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth fourteenth fifteenth sixteenth seventeenth eighteenth nineteenth twentieth thirtieth", "c": "NOT-RENDERED", "why": "Internal matching vocabulary for spoken dates in the checkpoint reader."},
  {"s": "proposed. No copy saved here yet.", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "· Checking the source…", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "· Live text can still change.", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "· Typed answers stay silent.", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "· calendar ending", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "” · Live text can still change.", "c": "FRAGMENT", "why": "Part of a composed evidence label, selection summary or save receipt."},
  {"s": "”. Check the recipient, terms, approved prices, tax and arithmetic. Ask about any missing details before preparing a draft. When verified, show the RichBrief quote review control here with the sources. Leave sending to me. The invitation lists", "c": "FRAGMENT", "why": "Part of the editable quote request inserted into the composer."},
  {"s": "the panel has been observed since it became a panel, so its class was left as it is", "c": "NOT-RENDERED", "why": "The reason the RichCleaner panel is kept hidden instead of closed. It goes to the native log only and no window displays it."},
  // Correct, Done and Undo on a call's page (call-actions.js; RichBrief everyday PRD section 2, round 148).
  {"s": "Corrected by you,", "c": "ACTIONABLE", "why": "A notes line he corrected on a call's page or through Rich (round 148): the date follows, and Undo on the same line puts it back.", "control": ".ca-tagline .ca-link"},
  {"s": "Closed on your word,", "c": "ACTIONABLE", "why": "A notes item closed on his word (round 148): the date follows, and Undo on the same line reopens it.", "control": ".ca-tagline .ca-link"},
  {"s": "Fixed in the notes. The recording is unchanged.", "c": "ACTIONABLE", "why": "Said only after the app saved his correction; Undo beside it reverses it.", "control": ".ca-said .desk-btn"},
  {"s": "Nothing changed: the notes could not be saved.", "c": "ACTIONABLE", "why": "The window could not reach the app's one write; the line's Correct and Done stay in place to try again.", "control": ".ca-acts .desk-btn"},
  {"s": "Put back as it was.", "c": "INFORMATIONAL", "why": "Said after Undo of a correction was saved; the line reads as it did."},
  {"s": "Saved. The notes could not be read again; reopen the call to see them.", "c": "ACTIONABLE", "why": "The change was saved but re-reading the notes failed; going back to the list and opening the call reads them again.", "control": "[data-cc-back]"},
  {"s": "Correct this line", "c": "CONTROL", "why": "The accessible name of the inline correction field on a notes line (round 148)."},
  // RichBrief history, call details and meeting settings.
  {"s": "(invited). The invitation does not establish who spoke.", "c": "FRAGMENT", "why": "Qualifies the names supplied by the invitation."},
  {"s": ", across your companies", "c": "FRAGMENT", "why": "Company scope after the number of calls."},
  {"s": "</span></span><span class=\"cc-call-st is-", "c": "FRAGMENT", "why": "Markup between the company and the call status."},
  {"s": "<div class=\"fl-body\"><img src=\"assets/app-icons/richbrief-128.png\" width=\"50\" height=\"50\" alt=\"\"><div class=\"fl-text\"><p class=\"fl-app-name\">RichBrief</p><p class=\"fl-title\"></p><p class=\"fl-sub\">Starts in 1 minute.</p><div class=\"fl-actions\"><span class=\"desk-btn desk-btn--primary\">Take Notes</span><span class=\"desk-btn\">Not this one</span></div></div></div>", "c": "INFORMATIONAL", "why": "Inert example of the next prompt in settings."},
  {"s": "<p>Typed search looks at titles, people, dates and the notes’ own words. Rich can look for the idea instead.</p>", "c": "INFORMATIONAL", "why": "Explains literal search alongside the option to ask Rich."},
  {"s": "Ask Rich instead", "c": "CONTROL", "why": "Opens the question editor from a search without results."},
  {"s": "How Rich helps", "c": "CONTROL", "why": "Opens the meeting behavior comparison."},
  {"s": "It reads open in the record again.", "c": "INFORMATIONAL", "why": "Confirms a successful undo of a completed action."},
  {"s": "Microphone · speaker not identified", "c": "INFORMATIONAL", "why": "Source channel label without a speaker attribution."},
  {"s": "No choice is needed.", "c": "INFORMATIONAL", "why": "Meeting help is active from the start."},
  {"s": "No more calls on your calendar today.", "c": "INFORMATIONAL", "why": "No scheduled events remain today."},
  {"s": "No recorded calls yet.", "c": "INFORMATIONAL", "why": "An empty history has no recording to work on."},
  {"s": "Notes being written", "c": "INFORMATIONAL", "why": "A saved recording is being processed."},
  {"s": "Open transcript ·", "c": "CONTROL", "why": "Dated link to a cited passage."},
  {"s": "People these words match", "c": "INFORMATIONAL", "why": "Heading over matching invitation names."},
  {"s": "RichBrief · Settings", "c": "INFORMATIONAL", "why": "Breadcrumb for the behavior comparison."},
  {"s": "Search your calls: a person, a company, a word or a date", "c": "CONTROL", "why": "Search field placeholder."},
  {"s": "Show all calls", "c": "CONTROL", "why": "Clears the active filter."},
  {"s": "Take Notes was pressed at", "c": "FRAGMENT", "why": "Time the current recording started."},
  {"s": "The prompt offers Take Notes and Earlier calls. Nothing prepared shows until you press it.", "c": "INFORMATIONAL", "why": "Explains the active preparation choice."},
  {"s": "The prompt offers Take Notes and Not this one, nothing else. What was said before stays one question away: ask Rich.", "c": "INFORMATIONAL", "why": "Explains the prompt under On demand."},
  {"s": "The recording as it was heard. It is never edited. A channel alone cannot identify a speaker.", "c": "INFORMATIONAL", "why": "Identifies the original transcript and the limits of channel labels."},
  {"s": "What this changes next", "c": "INFORMATIONAL", "why": "Heading above the next prompt example."},
  {"s": "Whatever you pick, one click still starts notes and nothing is recorded without it. Everything marked No stays available whenever you ask. Preparing for a call needs your calendar connected. You can change this any time without losing your notes.", "c": "INFORMATIONAL", "why": "Describes the meaning of the comparison and who starts recording."},
  {"s": "Your next call:", "c": "INFORMATIONAL", "why": "Introduces the next timed invitation."},
  {"s": "closed on your word. Undo is on the line.", "c": "ACTIONABLE", "why": "Undo on the corresponding closed item reopens it.", "control": ".ca-line.is-closed .ca-link"},
  {"s": "is in use because it is the default.", "c": "FRAGMENT", "why": "Explains why the current behavior is active."},
  {"s": "is in use, by your choice.", "c": "FRAGMENT", "why": "Describes a saved explicit preference."},
  {"s": "notes being written", "c": "INFORMATIONAL", "why": "No action required while notes are being prepared."},
  {"s":"</p><p><button type=\"button\" class=\"desk-btn\">That was on purpose</button> turns this into a private line and removes the title.</p>","c":"ACTIONABLE","why":"An unanswered prompt can be made private from the call page.","control":".cc-box button"},
  {"s":"<p><b>No notes, your choice.</b> Nothing was recorded. No title, names or invitation were kept with this call.</p><p>Rich never raises this call or asks about it.</p>","c":"INFORMATIONAL","why":"No further intervention for a deliberate skip."},
  {"s":"<p><b>No notes. Reason not known.</b> Rich treats this as a call you may have skipped on purpose and never raises it.</p><p>A calendar entry alone does not show that the call happened or that you were on it.</p>","c":"INFORMATIONAL","why":"The reason for an unrecorded interval cannot be established."},
  {"s":"<p><b>Not recorded. The prompt was not answered.</b>","c":"FRAGMENT","why":"Only a shown prompt counts as unanswered."},
  {"s":"<p><b>Recording failed.</b> No saved audio could be verified.</p>","c":"INFORMATIONAL","why":"No recording available for this attempt."},
  {"s":"Could not mark this call private. Try again.","c":"ACTIONABLE","why":"Retry marking the call private without leaving the page.","control":".cc-box button"},
  {"s":"Could not read the call status.","c":"INFORMATIONAL","why":"Read failure reported with a retry button on the page."},
  {"s":"Could not read the status of unrecorded calls.","c":"ACTIONABLE","why":"Reload the call list without disturbing any recordings.","control":"[data-cc-reload]"},
  {"s":"No matching calendar entry available.","c":"INFORMATIONAL","why":"There is no available match in the connected calendar."},
  {"s":"No saved audio could be verified.","c":"INFORMATIONAL","why":"No saved audio for the failed attempt."},
  {"s":"Nothing says why. A calendar entry alone proves nothing.","c":"INFORMATIONAL","why":"Calendar evidence alone never establishes attendance."},
  {"s":"On your calendar then:","c":"FRAGMENT","why":"Labels calendar evidence separately from the observed interval."},
  {"s":"This call is no longer waiting for a choice.","c":"INFORMATIONAL","why":"The earlier prompt has already changed state."},
  {"s":"no notes, reason not known","c":"INFORMATIONAL","why":"The call was observed but no reliable reason for the gap exists."},
  {"s":"no notes, your choice","c":"INFORMATIONAL","why":"A private call needs no follow-up."},
  {"s":"prompt not answered","c":"INFORMATIONAL","why":"The observed prompt was left unanswered."},
  {"s":"recording failed at","c":"FRAGMENT","why":"Introduces the observed failure time."},
  {"s":"</span><button type=\"button\" class=\"desk-btn desk-btn--primary fl-ask\" data-act=\"ask\">Ask Rich</button></div><div class=\"fl-fail\" role=\"alert\"><svg class=\"rb-ico\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M12 9v4\"/><path d=\"M12 17h.01\"/><path d=\"M10.3 3.9 2.4 17.5A2 2 0 0 0 4.1 20.5h15.8a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z\"/></svg><div><b>Not recording.</b> Stopped at","c":"ACTIONABLE","why":"An active failure offers Try again.","control":"[data-act=\"retry\"]"},
  {"s":"<div class=\"fl-rec\"><span class=\"fl-rec-dot\" aria-hidden=\"true\"></span><span class=\"fl-rec-fold\"><span class=\"fl-rec-label\">Not recording</span></span><button type=\"button\" class=\"desk-btn fl-stop\" data-act=\"finish\">Finish meeting</button><span class=\"fl-rec-time\">","c":"ACTIONABLE","why":"Finish meeting only dismisses this failed attempt.","control":"[data-act=\"finish\"]"},
  {"s":"<p><b>Partial.</b> The recording stopped at","c":"FRAGMENT","why":"Introduces the start of a known recording gap."},
  {"s":"<p><b>The recording failed at","c":"FRAGMENT","why":"Introduces the time a saved recording broke."},
  {"s":"Less than a second was saved.","c":"INFORMATIONAL","why":"A flushed fraction is less than one second."},
  {"s":"Nothing since then is being kept.</div><button type=\"button\" class=\"desk-btn desk-btn--primary\" data-act=\"retry\">Try again</button></div><p class=\"fl-error\" role=\"status\" hidden></p>","c":"ACTIONABLE","why":"Try again is available beside the warning.","control":"[data-act=\"retry\"]"},
  {"s":"RichBrief: not recording","c":"INFORMATIONAL","why":"Accessible label for a stopped recorder."},
  {"s":"Saved audio through","c":"FRAGMENT","why":"Labels the last known recording time."},
  {"s":"and started again at","c":"FRAGMENT","why":"Introduces the resumption time."},
  {"s":"is-rec is-failed has-under","c":"NOT-RENDERED","why":"Recording failure panel CSS classes."},
  {"s":"of audio was saved.","c":"FRAGMENT","why":"Completes a description of the saved interval."},
  {"s":"partial · stopped at","c":"FRAGMENT","why":"Labels the end of the first segment."},
  {"s": "on your calendar", "c": "INFORMATIONAL", "why": "An invitation is distinct from a recording."},
  {"s": "saved · no transcript", "c": "INFORMATIONAL", "why": "A recording is saved but the transcript is missing."},
  {"s": "· <span class=\"cc-call-st is-", "c": "FRAGMENT", "why": "Inline status markup following the time range."},
  {"s": "· Your actions", "c": "FRAGMENT", "why": "Count of action items in the notes."},
  {"s": ", but reading the calendar failed. Not connected yet.", "c": "FRAGMENT", "why": "Part of the failed first check around the verified address. Try again repeats the check."},
  {"s": "Checking your calendar…", "c": "INFORMATIONAL", "why": "RichBrief is checking identity and syncing. No action is needed until that finishes."},
  {"s": "Couldn’t start the connection.", "c": "ACTIONABLE", "why": "The connection did not start. The current Calendar action stays available.", "control": "#bp-calendar"},
  {"s": "Finish in your browser.", "c": "ACTIONABLE", "why": "Google handles approval in the browser. Cancel in the Calendar row ends the pending attempt.", "control": "#bp-calendar"},
  {"s": "Not connected yet.", "c": "ACTIONABLE", "why": "Try again retries the failed browser launch or calendar check in the same row.", "control": "#bp-calendar"},
  {"s": "Opening your browser…", "c": "ACTIONABLE", "why": "Google handles approval in the browser. Cancel in the Calendar row ends the pending attempt.", "control": "#bp-calendar"},
  {"s": "Rich can’t prepare your calls until you reconnect. Take Notes still works.", "c": "ACTIONABLE", "why": "Reconnect renews the expired calendar permission.", "control": "#bp-calendar"},
  {"s": "RichBrief couldn’t open your default browser, so nothing was connected.", "c": "ACTIONABLE", "why": "Try again retries the failed browser launch or calendar check in the same row.", "control": "#bp-calendar"},
  {"s": ": no email, no files.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "A work account may need an admin’s approval first.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Add your account in System Settings, under Internet Accounts, then check again. Or choose another calendar.", "c": "ACTIONABLE", "why": "The Calendar row offers the check or another calendar after this outcome.", "control": "#bp-calendar", "fixture": null},
  {"s": "Allow Full Access in the macOS window.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Calendar on this Mac", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "Choose a calendar, then what Rich can do with it.", "c": "ACTIONABLE", "why": "The three calendar source buttons appear in the same group.", "control": ".rb-cal-source", "fixture": null},
  {"s": "Choose another calendar in RichBrief settings.", "c": "ACTIONABLE", "why": "A new grant needs an available provider.", "control": "#bp-calendar", "fixture": null},
  {"s": "Connected. New sign-ins aren’t available in this version.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "Direct connection is unavailable. If your Google account is in Calendar on this Mac, choose Apple Calendar.", "c": "ACTIONABLE", "why": "The picker offers Apple Calendar for accounts already on this Mac.", "control": ".rb-cal-source[data-src=apple]", "fixture": null},
  {"s": "Direct connection is unavailable. If your Outlook account is in Calendar on this Mac, choose Apple Calendar.", "c": "ACTIONABLE", "why": "The picker offers Apple Calendar for accounts already on this Mac.", "control": ".rb-cal-source[data-src=apple]", "fixture": null},
  {"s": "Google Calendar is available for testing. Google may show an unverified app warning.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "Rich checks the saved permission on this Mac.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "Use your saved permission for", "c": "ACTIONABLE", "why": "This card checks the existing grant on this Mac.", "control": "button.rb-cal-source", "fixture": null},
  {"s": "With Apple Calendar, you finish inviting guests in Calendar on this Mac.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "With Google Calendar, Rich can invite guests directly.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "With Outlook, Rich can invite guests directly.", "c": "INFORMATIONAL", "why": "Describes the available registration or the permission already saved on this Mac."},
  {"s": "Choose another calendar", "c": "ACTIONABLE", "why": "The Calendar row offers the check or another calendar after this outcome.", "control": "#bp-calendar", "fixture": null},
  {"s": "Gmail or Google Workspace. You sign in to Google in your browser.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "If Microsoft asks for an account, choose", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "Microsoft asks you to sign in, then asks", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "Microsoft opens once in your browser. A work account may need an admin’s approval there.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Pick one way in. Directly, Rich can invite guests and Google or Microsoft confirms each change. Through Apple Calendar, changes are saved on this Mac and Calendar syncs them. Either way, each meeting prompts you once.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Rich can’t create events: Calendar has no writable default calendar.", "c": "ACTIONABLE", "why": "The Calendar row offers the check or another calendar after this outcome.", "control": "#bp-calendar", "fixture": null},
  {"s": "Rich changes events only on your main Outlook calendar, after you approve.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Rich no longer changes events. Microsoft still lists the permission to change them until you remove it in your Microsoft account.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Rich no longer changes events. macOS still lists Full Access for RichOS; RichOS keeps Rich to reading.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Rich prepares for your calls. He can also create, move, edit or cancel events", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "Sign in with the account Rich should use. Microsoft then asks", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "The calendars already in Calendar on this Mac, from any account. macOS asks first. No browser.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "The switch takes effect at once.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Which calendar should Rich use?", "c": "ACTIONABLE", "why": "The three calendar source buttons appear in the same group.", "control": ".rb-cal-source", "fixture": null},
  {"s": "Work, school or personal, also if you use Outlook only in a browser. You sign in to Microsoft in your browser.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "Your Google or Outlook account may also be in Calendar on this Mac.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "access was not allowed", "c": "ACTIONABLE", "why": "The Calendar row offers the check or another calendar after this outcome.", "control": "#bp-calendar", "fixture": null},
  {"s": "already allows both, so the switch takes effect at once, without", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "and changes them", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "are saved in Calendar on this Mac. It syncs them to each calendar’s account, which can notify guests.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "go to Google, which can notify guests.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "go to Microsoft, which can notify guests.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "in Calendar on this Mac, new ones on your default calendar", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "macOS already gives RichOS full access to your calendars.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "macOS asks once, in its own window. Nothing opens in your browser.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "macOS asks to give RichOS full access to your calendars, whichever you choose.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "macOS has no read-only option for apps. With Read only, RichOS itself keeps Rich from adding, changing or deleting events.", "c": "INFORMATIONAL", "why": "Explains where consent happens, how the provider handles changes or what the current grant permits."},
  {"s": "opens once in your browser for", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "opens once in your browser, where you choose the account.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "opens once in your browser.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "relevant details to the AI provider RichOS is set up to use, when needed. With Read and manage events, changes you approve", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "setup isn’t available in this build.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "that matches your choice is checked here, without", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "the calendars in Calendar on this Mac, from every account set up there, private events included: titles, times, locations, descriptions, guests and links.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "you to accept that RichBrief reads your calendars and the ones shared with you", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "your Outlook calendars and the ones shared with you, private events included: titles, times, locations, descriptions, guests and links.", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "your main Outlook calendar", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": "your primary calendar", "c": "FRAGMENT", "why": "Part of the selected provider’s calendar notice, permission choice or connection status."},
  {"s": ", in Calendar on this Mac", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": ", your default calendar", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "Calendar on this Mac doesn’t let apps add guests. I create the event without guests and open it in Calendar, where you add", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "Create, then open in Calendar", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "Done in Outlook.", "c": "INFORMATIONAL", "why": "Receipt for an approved calendar change, identifying where it was saved."},
  {"s": "I can’t confirm this change. Check", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "If the change went through,", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "Open in Calendar to check", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "Open in Calendar to invite", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "Saved on this Mac", "c": "INFORMATIONAL", "why": "Receipt for an approved calendar change, identifying where it was saved."},
  {"s": "Saved on this Mac, without guests.", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "Saved on this Mac. Calendar syncs the change to", "c": "INFORMATIONAL", "why": "Receipt for an approved calendar change, identifying where it was saved."},
  {"s": "after you approved.", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "and send the invitation. To have me send invitations, connect Google or Microsoft directly.", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "before you ask me again", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "before you ask me again.", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "can’t be invited from RichOS.", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "didn’t confirm the change in time. Check", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "Saved on this Mac.", "c": "INFORMATIONAL", "why": "Part of the Apple appointment receipt with the current guest list."},
  {"s": "and sends the invitation when it syncs to iCloud", "c": "FRAGMENT", "why": "Part of the Apple appointment receipt with the current guest list."},
  {"s": "and sends the invitations when it syncs to iCloud", "c": "FRAGMENT", "why": "Part of the Apple appointment receipt with the current guest list."},
  {"s": "Calendar syncs the event to iCloud.", "c": "FRAGMENT", "why": "Part of the Apple appointment receipt with the current guest list."},
  {"s": "I can’t check the guest list in Calendar.", "c": "ACTIONABLE", "why": "The invitation handoff identifies the guest with a button to open the appointment in Calendar.", "control": ".rb-calx .rb-acts button", "fixture": null},
  {"s": "main Outlook calendar of", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "primary calendar of", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "was asked to notify", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "was edited in", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "wasn’t asked to notify anyone.", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "will be asked to notify", "c": "FRAGMENT", "why": "Part of the review or receipt with the actual provider, event and guest names."},
  {"s": "Calendar access for RichOS is", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Calendar access for RichOS is off in macOS", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Calendar on this Mac has no calendars, so", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Check and connect", "c": "ACTIONABLE", "why": "The Apple choice checks existing access or tells the user how to turn it on.", "control": ".rb-cal-pick", "fixture": null},
  {"s": "Choose a default calendar you can change in Calendar settings, then check again. Or connect with Read only.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Connect the Microsoft account your calendar is on.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "If you asked for approval on Microsoft’s page, Microsoft tells you when it’s decided.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Microsoft couldn’t open an Outlook calendar for this account, so", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Nothing opens in your browser.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "Open Privacy settings", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Rich can’t prepare your calls until Full Access is back. Take Notes still works.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "System Settings didn’t open.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Then connect again.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Turn on in System Settings", "c": "ACTIONABLE", "why": "The Apple choice checks existing access or tells the user how to turn it on.", "control": ".rb-cal-pick", "fixture": null},
  {"s": "Your organization must approve RichBrief first", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Your organization must approve RichBrief first, so", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "in macOS, so", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "macOS already allows it, so nothing else opens.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "macOS now lets RichOS add events only, so Rich can’t read your calendars.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "nothing was connected.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "set to Add Only", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": ", as you chose.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": ", press Command-Q, then open RichOS.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "After it opens, RichBrief finishes connecting with your choice.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "Apple Calendar with", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Calendar access for RichOS was turned off in macOS.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Finish in System Settings.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Full Access back on", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "If you haven’t yet, open Privacy settings first.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Quit and reopen RichOS to", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Reading Calendar on this Mac again…", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "Reading the calendars in Calendar on this Mac…", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "RichBrief reads Calendar on this Mac again when RichOS opens.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "RichBrief then switches by itself.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "RichOS reopened, but calendar access for RichOS is still off in macOS.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "RichOS reopened, but macOS still doesn’t give it calendar access, so", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "RichOS reopened, but reading Calendar on this Mac failed, so nothing was connected.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "To switch anyway, turn", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Try again keeps your choice, Apple Calendar with", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Try again switches to Apple Calendar with", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Turn RichOS back on", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Turn on Full Access for RichOS in System Settings, then quit and reopen RichOS once more.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Turn on RichOS", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Until then Rich can’t prepare your calls. Take Notes still works.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "We couldn’t read Calendar on this Mac, so the calendar didn’t change.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "finish connecting Apple Calendar.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "in System Settings. Turn on Full Access under Privacy & Security, then Calendars, then quit and reopen RichOS once more.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "in macOS. macOS asks only once. Choosing shows you where to turn on Full Access, which macOS needs even for reading. Then you quit and reopen RichOS.", "c": "ACTIONABLE", "why": "The Apple choice checks existing access or tells the user how to turn it on.", "control": ".rb-cal-pick", "fixture": null},
  {"s": "macOS asks only once. Turn", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "macOS calendar access wasn’t allowed, so nothing was connected.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "macOS didn’t allow calendar access, so", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "macOS gave RichOS access.", "c": "INFORMATIONAL", "why": "Explains what macOS will do when connecting."},
  {"s": "macOS gives RichOS calendar access only after RichOS is quit and opened again. If you turned", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "macOS lets RichOS add events only, so it can’t read your calendars and nothing was connected.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "on Full Access", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "on Full Access for RichOS in System Settings, under Privacy & Security, then Calendars. macOS then asks to quit and reopen RichOS: choose Quit & Reopen.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "once it is read.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "read Calendar again.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "switch to Apple Calendar.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "the calendar didn’t change.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "under Calendars. macOS then asks to quit RichOS: choose Quit & Reopen.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Quit and reopen RichOS to read Calendar again", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "macOS gives RichOS calendar access only after RichOS is quit and opened again. Until then meetings won’t prompt from the calendar.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": ") and finishes connecting when RichOS opens again.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": ") and switches once RichOS opens again and has read it.", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Rich can’t prepare your calls until it’s back on. Take Notes still works.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "Rich can’t read Calendar on this Mac, so meetings won’t prompt from the calendar.", "c": "ACTIONABLE", "why": "Calendar connection recovery offers a new selection, a check or the Calendars privacy pane.", "control": "#bp-calendar", "fixture": null},
  {"s": "RichBrief keeps your choice (Apple Calendar with", "c": "FRAGMENT", "why": "Part of the Calendar row explanation for the current provider and access state."},
  {"s": "Choose a calendar and access level.", "c": "ACTIONABLE", "why": "The Calendar control opens the source and permission choices again.", "control": "#bp-calendar"},
  {"s": "The calendar changed. Try again.", "c": "ACTIONABLE", "why": "The connection did not start. The current Calendar action stays available.", "control": "#bp-calendar"},
  {"s": "We couldn’t check the calendar", "c": "FRAGMENT", "why": "Part of the change failure message around the replacement address. The original account stays in use."},
  {"s": "We couldn’t check your calendar.", "c": "ACTIONABLE", "why": "Try again retries the failed browser launch or calendar check in the same row.", "control": "#bp-calendar"},
  {"s": "and only its invitations.", "c": "FRAGMENT", "why": "Part of a progress sentence about checking one account while using the current one."},
  {"s": "Example without a calendar", "c": "INFORMATIONAL", "why": "Labels the example in the comparison."},
  {"s": "Finish signing in first.", "c": "INFORMATIONAL", "why": "The pending account sign-in finishes before another change."},
  {"s": "No calendar entry.", "c": "INFORMATIONAL", "why": "The detected call has no associated invitation."},
  {"s": "No calendar is connected.", "c": "ACTIONABLE", "why": "Connect calendar starts a first connection.", "control": "#bp-calendar"},
  {"s": "After this update, choose your Apple calendar once more to reconnect it.", "c": "ACTIONABLE", "why": "Select the Apple calendar after updating.", "control": "#bp-calendar"},
  {"s": "Not connected. Take Notes still works on any call. Rich cannot prepare and a prompt carries no title.", "c": "ACTIONABLE", "why": "Connect calendar enables preparation from invitations.", "control": "#bp-calendar"},
  {"s":"<div class=\"fl-first\"><p>Recording and transcription happen on this Mac. To write your notes, RichOS sends the text of the transcript to your AI provider. It does the same with the passages Rich reads when you ask him about a call.</p><button type=\"button\" class=\"desk-btn\" data-act=\"first-ok\">OK</button></div>","c":"INFORMATIONAL","why":"Explains processing on the first recording and in settings."},
  {"s":"Nothing to decide.","c":"INFORMATIONAL","why":"Identifies the active help level in the first-use comparison."},
  {"s":"Recording and transcription happen on this Mac. To write your notes, RichOS sends the text of the transcript to your AI provider. It does the same with the passages Rich reads when you ask him about a call.","c":"INFORMATIONAL","why":"Explains processing on the first recording and in settings."},
  {"s":"is in use. This is also in RichBrief’s settings.","c":"INFORMATIONAL","why":"Identifies the active help level in the first-use comparison."},
  {"s":"Calls with no recording are not counted here.","c":"INFORMATIONAL","why":"Explains a limit on the coverage totals."},
  {"s":"Unrecorded calls in this period, company unknown:","c":"INFORMATIONAL","why":"Anonymous gap totals lack a verified company."},
  {"s":"Rich couldn’t answer this question. Try again.","c":"ACTIONABLE","control":".fl-page-foot button","fixture":null,"why":"The same question can be asked again in the current prompt."},
  {"s":"The invitation or earlier calls changed. Open Earlier calls again.","c":"ACTIONABLE","control":".fl-earlier","fixture":null,"why":"The user can recheck the current meeting without using an old answer."},
  {"s":"The first minute was saved.","c":"INFORMATIONAL","why":"Exactly one minute of audio survived."},
  {"s":"minutes were saved.","c":"FRAGMENT","why":"The retained number of whole minutes precedes this fragment."},
  {"s":"Rich could not verify one or more sources for this answer.","c":"INFORMATIONAL","why":"A recording source failed a new verification."},
  {"s":"Open the chat to check Rich’s reply.","c":"ACTIONABLE","control":"[data-act=conversation]","fixture":null,"why":"The chat contains the full result and any requested controls."},
  {"s":"This recording or its company changed. Ask again on the current call.","c":"ACTIONABLE","control":".fl-ask","fixture":null,"why":"A stale response cannot be shown over another company."},
  {"s":"How the terms changed","c":"INFORMATIONAL","why":"Labels the earlier and later original passages in a comparison."},
  {"s": "</span><button type=\"button\" class=\"desk-btn\" data-purpose=\"", "c": "FRAGMENT", "why": "A count with no names, linked to the private choice."},
  {"s": "call today has no notes.", "c": "FRAGMENT", "why": "A count with no names, linked to the private choice."},
  {"s": "calls today have no notes.", "c": "FRAGMENT", "why": "A count with no names, linked to the private choice."},
  {"s": "The notes could not be finished.", "c": "ACTIONABLE", "control": "[data-cc-retry]", "fixture": "calls-retry", "why": "Retry the failed job from this call."},
  {"s": "Could not restart these notes. Check that the recording or transcript is still available.", "c": "ACTIONABLE", "control": "[data-cc-retry]", "fixture": "calls-restart", "why": "Retry the failed job from this call."},
  {"s":"Rich is writing another call’s notes. Try again in a moment.","c":"INFORMATIONAL","why":"Reports the current processing state. No action is required."},
  {"s":"The call is still being processed. Try again when its notes are ready.","c":"INFORMATIONAL","why":"Reports the current processing state. No action is required."},
  {"s":"Writing your notes…","c":"INFORMATIONAL","why":"Reports the current processing state. No action is required."},
  {"s":"<div class=\"cc-box\"><p><b>Recording saved.</b> The notes are being written and will appear here. Nothing else needs you.</p></div>","c":"INFORMATIONAL","why":"Reports saved audio or processing on the call."},
  {"s":"Notes being written…","c":"INFORMATIONAL","why":"Reports saved audio or processing on the call."},
  {"s":"Nothing after that.","c":"INFORMATIONAL","why":"Reports saved audio or processing on the call."},
  {"s": "this call has no conversation to say it in", "c": "NOT-RENDERED", "why": "An internal answer: the notes of a held call are never said in a conversation; logged only."},
  {"s":"Open the call","c":"CONTROL","why":"Opens the exact saved call."},
  {"s":"Open what was saved","c":"CONTROL","why":"Opens the exact saved call."},
  {"s":"Recording failed at","c":"INFORMATIONAL","why":"Reports saved audio or processing on the call."},
  {"s":"Saved less than a second.","c":"INFORMATIONAL","why":"Reports saved audio or processing on the call."},
  {"s":"<p role=\"status\">The notes could not be finished.</p>","c":"INFORMATIONAL","why":"Describes the saved portion of an interrupted call."},
  {"s":"No notes are available.","c":"INFORMATIONAL","why":"Describes the saved portion of an interrupted call."},
  {"s":"No transcript or notes are available.","c":"INFORMATIONAL","why":"Describes the saved portion of an interrupted call."},
  {"s":"Saved: the first","c":"FRAGMENT","why":"Describes the saved portion of an interrupted call."},
  {"s":"audio and transcript","c":"FRAGMENT","why":"Describes the saved portion of an interrupted call."},
  {"s":"<button class=\"cc-back\" type=\"button\">Back to your calls</button><h2 tabindex=\"-1\">From Rich today</h2>","c":"INFORMATIONAL","why":"Describes the source and limits of a decision comparison on request."},
  {"s":"From Rich today","c":"INFORMATIONAL","why":"Describes the source and limits of a decision comparison on request."},
  {"s":"I have not checked any document for the old decision.","c":"INFORMATIONAL","why":"Describes the source and limits of a decision comparison on request."},
  {"s":"Two calls disagree.","c":"INFORMATIONAL","why":"Describes the source and limits of a decision comparison on request."},
  {"s": ", so access for", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": ", so nothing changed.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": ", so nothing was connected.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "A saved permission for", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Change what Rich can do with", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Check and reconnect", "c": "CONTROL", "why": "Label in the Calendar permission choice or its current value."},
  {"s": "Checking the calendar", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Checking the new permission for", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "What RichBrief does with your calendar data", "c": "INFORMATIONAL", "why": "Heading above both access choices."},
  {"s": "RichBrief privacy policy", "c": "CONTROL", "why": "Link to the notice on the RichOS website."},
  {"s": "in your browser.", "c": "FRAGMENT", "why": "End of the fallback message if the policy link cannot open. The link remains in the notice."},
  {"s": "your primary and shared calendars, private events included: titles, times, locations, descriptions, guests and links.", "c": "INFORMATIONAL", "why": "Calendar data included in either access choice."},
  {"s": "events on this Mac until you disconnect.", "c": "INFORMATIONAL", "why": "Where and how long RichBrief keeps calendar data."},
  {"s": "Disconnect removes downloaded events from this Mac and keeps your permission, notes and recordings.", "c": "INFORMATIONAL", "why": "Explains which data remains after disconnecting a calendar."},
  {"s": "it to prepare you for calls, name meetings in call prompts and handle your calendar requests.", "c": "INFORMATIONAL", "why": "What RichBrief uses calendar details for."},
  {"s": "Choose one to continue", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Choose the account Rich should use. Google then asks", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Choose to change it", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Google allowed reading only, so Rich can’t change events.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Google asks which account to use, then", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Google didn’t allow reading your calendars", "c": "ACTIONABLE", "why": "Calendar connection action remains on the row to retry.", "control": "#bp-calendar", "fixture": null},
  {"s": "If Google asks for an account, choose", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Nothing changes until you choose.", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Nothing is connected until you choose.", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Read and manage events", "c": "CONTROL", "why": "Label in the Calendar permission choice or its current value."},
  {"s": "Rich can change events again, each only after you approve it.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich keeps the current permission until the new one is checked.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich keeps using it until a new account is checked.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich needs to read your invitations to prepare for your calls.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich no longer changes events.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich prepares for your calls. Your calendar never changes.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": "Rich uses this now", "c": "CONTROL", "why": "Label in the Calendar permission choice or its current value."},
  {"s": "The browser step timed out", "c": "ACTIONABLE", "why": "Calendar connection action remains on the row to retry.", "control": "#bp-calendar", "fixture": null},
  {"s": "To use another account, choose Change calendar.", "c": "ACTIONABLE", "why": "Change calendar in the same Calendar row.", "control": "#bp-calendar-other", "fixture": null},
  {"s": "Until the new account is checked, Rich keeps using", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Until then Rich keeps", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "What can Rich do with your calendar?", "c": "ACTIONABLE", "why": "Choose access in the Calendar row to continue.", "control": "button.rb-choice", "fixture": null},
  {"s": "Your browser didn’t open", "c": "ACTIONABLE", "why": "Calendar connection action remains on the row to retry.", "control": "#bp-calendar", "fixture": null},
  {"s": "access didn’t change.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "for permission to read all calendars on it and to “See, create, change and delete events on Google Calendars that you own”: no email, no files. Rich changes events only on your primary calendar, after you approve.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "for permission to read all calendars on it: no changes to events, no email, no files.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "has expired, so", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "is still expired.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "it is checked", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "rb-pill is-tint rb-cal-acc", "c": "NOT-RENDERED", "why": "Classes for the current Calendar permission."},
  {"s": "rb-pill is-yours rb-cal-cur", "c": "NOT-RENDERED", "why": "Classes for the current Calendar permission."},
  {"s": "the account didn’t change.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "the new account is checked", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "was not allowed", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Rich no longer changes events. Google still lists the editing permission until you remove it in your Google Account.", "c": "INFORMATIONAL", "why": "Explains access, preparation or the next Google consent step."},
  {"s": ", so it isn’t created twice.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": ": I can no longer change events on", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": ": RichBrief now uses", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "? Nothing changes until you approve.", "c": "ACTIONABLE", "why": "The confirmation buttons ask for an explicit decision.", "control": ".rb-calx button", "fixture": null},
  {"s": "Ask me again to change", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "Done on Google Calendar.", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "I can’t do that: I can only read", "c": "ACTIONABLE", "why": "Open RichBrief settings to manage Calendar access.", "control": ".rb-cal-answer .rb-acts button", "fixture": null},
  {"s": "I can’t do that: no calendar is connected.", "c": "ACTIONABLE", "why": "Open RichBrief settings to manage Calendar access.", "control": ".rb-cal-answer .rb-acts button", "fixture": null},
  {"s": "I can’t tell whether", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "I read and change your calendar only through RichBrief’s Calendar connection.", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "Not on your calendar", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "Nothing was changed.", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "Off your calendar", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "RichBrief connected the calendar (", "c": "NOT-RENDERED", "why": "Start of the button result sent privately to Rich after a successful calendar connection."},
  {"s": "changes require separate approval", "c": "NOT-RENDERED", "why": "Access level in the calendar connection button result. The approval card still controls each change."},
  {"s": "). Continue the calendar request from this conversation. Connecting is not approval to send invitations or change events. Do not repeat completed steps. [", "c": "NOT-RENDERED", "why": "Instruction to Rich in the button result. No user message is displayed."},
  {"s": "Open RichBrief settings", "c": "CONTROL", "why": "Opens the Calendar row from the conversation."},
  {"s": "Saved. The event is now", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "There are no guests to notify.", "c": "INFORMATIONAL", "why": "Calendar change, guest notification or Google verification status."},
  {"s": "This is the event now. Nothing changes until you approve again.", "c": "ACTIONABLE", "why": "The confirmation buttons ask for an explicit decision.", "control": ".rb-calx button", "fixture": null},
  {"s": "To let me change events, choose", "c": "ACTIONABLE", "why": "Open RichBrief settings to manage Calendar access.", "control": ".rb-cal-answer .rb-acts button", "fixture": null},
  {"s": "and change where it is", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "and this was for", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "is off your calendar.", "c": "FRAGMENT", "why": "Part of the calendar status, permission explanation or an account-specific message."},
  {"s": "under Change access in RichBrief’s settings. I would still ask you before each change.", "c": "ACTIONABLE", "why": "Open RichBrief settings to manage Calendar access.", "control": ".rb-cal-answer .rb-acts button", "fixture": null},
  {"s": "Check the RichMeet call and", "c": "FRAGMENT", "why": "Part of a receipt naming the call or calendar to check."},
  {"s": "I couldn’t confirm the calendar change. Check", "c": "FRAGMENT", "why": "Part of a receipt naming the call or calendar to check."},
  {"s": "I couldn’t confirm what changed.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "I left the calendar event alone. Check the call before trying again.", "c": "ACTIONABLE", "why": "Use the conversation to have Rich verify the call or opening and finish any pending calendar change.", "control": "#input", "fixture": null},
  {"s": "I left the calendar event alone. Check the call time before updating the calendar.", "c": "ACTIONABLE", "why": "Use the conversation to have Rich verify the call or opening and finish any pending calendar change.", "control": "#input", "fixture": null},
  {"s": "Renamed the RichMeet call to", "c": "FRAGMENT", "why": "Part of a receipt naming the call or calendar to check."},
  {"s": "RichMeet didn’t confirm the change.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "I left the calendar event alone. You can end the call on the host page.", "c": "ACTIONABLE", "why": "Ask Rich to open the host page for the current call.", "control": "#input", "fixture": null},
  {"s": "Could not open the link in your browser.", "c": "INFORMATIONAL", "why": "A toast reports that opening the selected source failed."},
  {"s": "Invalid web address.", "c": "UNREACHABLE", "why": "The answer link handler catches the native error and shows the browser toast instead."},
  {"s": "Not a conversation window.", "c": "UNREACHABLE", "why": "The answer link handler catches the native error and shows the browser toast instead."},
  {"s": "The RichMeet call is still in progress.", "c": "INFORMATIONAL", "why": "Reports why RichMeet refused cancellation."},
  {"s": "The RichMeet call and calendar event are unchanged.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "You kept the event. No need to send a cancellation.", "c": "INFORMATIONAL", "why": "Declining a linked cancellation leaves the call in place."},
  {"s": "The RichMeet call is canceled.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "The RichMeet call is canceled. Its guest link no longer works.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "The RichMeet call is updated.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "The calendar change failed. Ask me to update just the calendar event.", "c": "ACTIONABLE", "why": "Use the conversation to have Rich verify the call or opening and finish any pending calendar change.", "control": "#input", "fixture": null},
  {"s": "The call and calendar event are unchanged. Review the opening first.", "c": "ACTIONABLE", "why": "Use the conversation to have Rich verify the call or opening and finish any pending calendar change.", "control": "#input", "fixture": null},
  {"s": "There are no guests on this calendar event.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "This cancels the RichMeet call and the calendar event. The guest link will stop working.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "This changes both the RichMeet call and the calendar event. The guest link stays the same.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "Your RichMeet opening has unsaved changes.", "c": "INFORMATIONAL", "why": "Explains the joint approval or reports which changes were confirmed for the call and calendar."},
  {"s": "before trying again.", "c": "FRAGMENT", "why": "Part of a receipt naming the call or calendar to check."},
];
