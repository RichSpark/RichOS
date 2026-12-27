"use strict";

// The control remains the user's target. Keep both ends of the eye outside
// the switch and its explanation. On a crowded row the ring alone can fit.
(function () {
  function place(target, bounds, words, width = 32) {
    const height = width * 162 / 290;
    if (!(width > 0 && target.width > 0 && target.height > 0) ||
        target.left < bounds.left || target.right > bounds.right ||
        target.top < bounds.top || target.bottom > bounds.bottom) return null;
    const top = (target.top + target.bottom - height) / 2;
    for (const tip of ["left", "right"]) {
      const left = tip === "left" ? target.right + 3 : target.left - width - 3;
      if (left < bounds.left + 4 || left + width > bounds.right - 4 ||
          top < bounds.top || top + height > bounds.bottom) continue;
      if (words.some(r => left < r.right + 2 && left + width > r.left - 2 &&
          top < r.bottom + 1 && top + height > r.top - 1)) continue;
      return { left, top, tip, width, height };
    }
    return null;
  }

  function find(panel, selector) {
    const matches = Array.from(panel.querySelectorAll(selector))
      .filter(n => n.getClientRects().length && !n.closest("[hidden], [inert]"));
    if (matches.length !== 1) return null;
    const button = matches[0];
    if (button.disabled || button.getAttribute("aria-disabled") === "true") return null;
    if (button.type === "checkbox") return { button, on: button.checked };
    const value = button.getAttribute("aria-checked") ?? button.getAttribute("aria-pressed");
    if (value === "true" || value === "false") return { button, on: value === "true" };
    if (button.getAttribute("role") === "switch" || value != null) return null;
    return { button };
  }

  // A later, validated correction from Rich replaces the router's offer.
  // Never put two different destinations behind identically named buttons.
  function offered(stream) {
    let current = null;
    for (const item of stream) {
      if (item.kind === "activity" && item.showControl) current = item.showControl;
    }
    return current;
  }

  // Only called on a person's press. The host resolves the approved ID
  // from the router or a successful display tool result. No prose or model selector.
  async function reveal({ id, panel, selector }) {
    let sheet;
    if (panel === "settings") {
      window.RichSettings?.openMenu();
      sheet = document.getElementById("set-menu");
    } else if (panel === "richscribe") {
      sheet = await window.RichDictation?.showControl(id);
    } else if (panel === "richglance") {
      sheet = await window.RichGlanceSettings?.showControl();
    }
    if (!sheet || sheet.hidden) return null;
    const control = find(sheet, selector);
    if (!control) return null;
    control.button.scrollIntoView({ block: "center", behavior: "instant" });
    return { sheet, ...control };
  }

  function position(button, bounds) {
    if (!button.isConnected) return null;
    const target = button.getBoundingClientRect();
    if (!target.width || !target.height || target.left < bounds.left ||
        target.top < bounds.top || target.bottom > bounds.bottom || target.right > bounds.right) return null;
    const doc = button.ownerDocument;
    const hit = doc.elementFromPoint(target.left + target.width / 2, target.top + target.height / 2);
    if (!hit || !button.contains(hit)) return null;
    const row = button.closest(".dict-body, #set-menu");
    if (!row) return null;
    const words = [];
    const range = doc.createRange();
    const walker = doc.createTreeWalker(row, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode(); text; text = walker.nextNode()) {
      if (!text.textContent.trim() || button.contains(text)) continue;
      range.selectNodeContents(text);
      words.push(...range.getClientRects());
    }
    for (const other of row.querySelectorAll("button, input, select, [role='switch']")) {
      if (!button.contains(other) && !other.contains(button)) words.push(...other.getClientRects());
    }
    return { target, eye: place(target, bounds, words) };
  }

  window.RichVisionGuide = { find, position, place, reveal, offered };
})();
