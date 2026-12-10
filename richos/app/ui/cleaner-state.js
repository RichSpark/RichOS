/* RichCleaner's state in one place (round 145), read by its own window and by the RichOS window's
   rail dot and Settings row, so the two never say different things.
   `cleaner` is `cleaner_status`, `scribe` is `dictation_status` (null when RichScribe has not
   answered), `files` how many files the window lists (a library with files was set up). */
(function () {
  "use strict";
  // What RichCleaner still needs, in the order the setup's gold button does them (rule 4):
  // RichScribe, the microphone, Accessibility, the folder. Another copy of RichOS holding the key
  // asks macOS for nothing here, as RichScribe's own sheet says; before RichScribe has answered,
  // its permissions are unknown, not missing.
  function needs(cleaner, scribe) {
    const c = cleaner || {}, s = scribe || {};
    const elsewhere = !scribe || s.owner === "other";
    const on = scribe ? !!s.on : !!c.scribeOn;
    return [
      !on && "scribe",
      !elsewhere && s.mic !== "allowed" && "mic",
      !elsewhere && s.ax !== "allowed" && "ax",
      c.folder && c.folder !== "ok" && "folder",
    ].filter(Boolean);
  }
  // The status button's word and mark (rule 8), and whether the rail shows its gold dot (rule 9).
  function of(cleaner, scribe, files) {
    const c = cleaner || {};
    const list = needs(c, scribe);
    const ever = !!c.setUp || !!c.enabled || (files || 0) > 0;
    let kind = "on", label = "On";
    if (!c.enabled) { kind = "off"; label = ever ? "Off" : "Not set up"; }
    else if (list.length) { kind = "warn"; label = "Needs you"; }
    else if (!c.voiceReady) { kind = "busy"; label = "Getting ready"; }
    return { needs: list, ever, kind, label, dot: !!c.enabled && list.length > 0 };
  }
  window.RichCleanerState = { needs, of };
})();
