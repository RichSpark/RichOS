"use strict";
// The writing-assistance privacy notice: one notice for both places that ask. The RichScribe
// menu shows it the first time you choose Clean up or Rewrite (dictation-menu.js); Settings
// shows the same panel when you turn on "Allow writing assistance with Claude" (dictation.js).
// Continue is the consent, Not now declines; the policy address opens through opener.rs's
// allowlist key. Its look is writing-notice.css, loaded by both pages.
window.RichWritingNotice = (function () {
  var notice = {
    title: "Writing assistance",
    copy: "Your text and editing instruction are sent to Claude using your current account. Your voice stays on this Mac. This uses your Claude subscription limits.",
    policy: "Anthropic's privacy policy",
    address: "www.anthropic.com/legal/privacy",
    decline: "Not now",
    accept: "Continue",
    icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/><path d="M12 8v4l3 2"/></svg>',
  };
  // `button(action, label, quiet)` is the caller's own button: each surface keeps its own action
  // names. The privacy action is "privacy", Not now is "cancel" and Continue is "consent".
  notice.body = function (button) {
    return '<p class="rp-copy">' + notice.copy + '</p>' +
      '<p class="rp-copy">' + button("privacy", notice.policy, true) + '<br><span class="rp-address">' + notice.address + '</span></p>';
  };
  notice.actions = function (button) {
    return button("cancel", notice.decline, true) + button("consent", notice.accept, false);
  };
  // The writing panel's frame: its head (icon, title, the destination when there is one), body and
  // actions. The menu draws every writing step in it; Settings draws the notice in it.
  notice.frame = function (title, meta, body, actions, titleId) {
    return '<div class="rp-head"><span class="rp-ic">' + notice.icon + '</span><div><h2 class="rp-title"' + (titleId ? ' id="' + titleId + '"' : '') + '>' + title + '</h2>' +
      (meta ? '<p class="rp-meta">' + meta + '</p>' : '') + '</div></div>' +
      '<div class="rp-body">' + body + '</div><div class="rp-acts"><span class="rp-spacer"></span>' + actions + '</div>';
  };
  return Object.freeze(notice);
})();
