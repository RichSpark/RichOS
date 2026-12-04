"use strict";
// The writing-assistance privacy notice: one wording for both places that ask. The RichScribe
// menu shows it the first time you choose Clean up or Rewrite (dictation-menu.js); Settings
// shows it when you turn on "Allow writing assistance with Claude" (dictation.js). Continue is
// the consent, Not now declines; the policy address opens through opener.rs's allowlist key.
window.RichWritingNotice = Object.freeze({
  title: "Writing assistance",
  copy: "Your text and editing instruction are sent to Claude using your current account. Your voice stays on this Mac. This uses your Claude subscription limits.",
  policy: "Anthropic's privacy policy",
  address: "www.anthropic.com/legal/privacy",
  decline: "Not now",
  accept: "Continue"
});
