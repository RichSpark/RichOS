"use strict";
// Round 170: RichVision's eye, drawn inline. The drawing is round 169.1's, its path data and gold
// unchanged; this only repeats it so the page can place it by its corners, make it blink on request,
// let it glance and give it its edge. The files in richvision/eye/ are the same drawings.
(function () {
  const LIDS = "M449,208c-45.2,0-90.3-23.4-134.1-69.5L304,127l10.9-11.5C358.7,69.4,403.8,46,449,46c0,0,0,0,0,0c45.2,0,90.3,23.4,134.1,69.5L594,127l-10.9,11.5C539.3,184.6,494.2,208,449,208z M350.8,127c33.3,31.5,66.3,47.5,98.2,47.5c32,0,65-16,98.2-47.5C514,95.5,481,79.5,449,79.5C417,79.5,384,95.5,350.8,127z";
  const OPENING = "M350.8,127c33.3,31.5,66.3,47.5,98.2,47.5c32,0,65-16,98.2-47.5C514,95.5,481,79.5,449,79.5C417,79.5,384,95.5,350.8,127z";
  const OUTER = "M449,208c-45.2,0-90.3-23.4-134.1-69.5L304,127l10.9-11.5C358.7,69.4,403.8,46,449,46c0,0,0,0,0,0c45.2,0,90.3,23.4,134.1,69.5L594,127l-10.9,11.5C539.3,184.6,494.2,208,449,208z";
  const SHIFT = 26;
  const RATIO = 162 / 290;
  let serial = 0;

  // opts: w (width in px), glance: "none" | "shift", look: "neutral" | "left" | "right",
  // blink: true for the eye that blinks. The corners are always at the left and right middle of the box.
  function svg(opts) {
    const o = Object.assign({ w: 32, glance: "none", look: "neutral", blink: false, halo: "none" }, opts);
    const id = "rve" + (++serial);
    const sign = o.look === "left" ? -1 : o.look === "right" ? 1 : 0;
    const dx = o.glance === "shift" ? sign * SHIFT : 0;
    const h = Math.round(o.w * RATIO * 100) / 100;
    let defs = `<linearGradient id="${id}g" gradientUnits="userSpaceOnUse" x1="338.8" y1="208" x2="559.2" y2="46">` +
      `<stop class="rv-s0" offset="0" stop-color="#90690F"/><stop class="rv-s1" offset="0.55" stop-color="#997214"/><stop class="rv-s2" offset="1" stop-color="#A07816"/></linearGradient>`;
    // The edge (the user's suggestion, round 170): a soft edge outside the lids, so the gold separates
    // from whatever is behind it. "split" is the one the eye at work has: white above the top lid and
    // black below the bottom one. "under" (white below) and "around" (white all round) were the other
    // two tried. It is drawn behind the eye
    // and kept out of the opening between the lids; the eye itself is unchanged. The edge runs on under
    // the lids and is cut off there, well inside the gold: cut off exactly at the outline it left a
    // thin light line between the gold and the shadow (the user saw it on a light page).
    let halo = "";
    const EDGES = { under: [["#fff", "bottom", 6, 5, 5, 0.95]], around: [["#fff", "all", 0, 9, 6, 0.9]], split: [["#fff", "top", -6, 5, 5, 0.95], ["#000", "bottom", 6, 5, 5, 0.8]] }[o.halo] || [];
    EDGES.forEach(([color, part, dy, stroke, blur, opacity], i) => {
      const y = part === "bottom" ? 127 : 6, hh = part === "all" ? 252 : part === "top" ? 121 : 131;
      defs += `<filter id="${id}f${i}" filterUnits="userSpaceOnUse" x="264" y="6" width="370" height="252"><feGaussianBlur stdDeviation="${blur}"/></filter>` +
        `<mask id="${id}o${i}" maskUnits="userSpaceOnUse" x="264" y="6" width="370" height="252"><rect x="264" y="${y}" width="370" height="${hh}" fill="#fff"/><path d="${OPENING}" fill="#000" stroke="#000" stroke-width="14"/></mask>`;
      halo += `<g mask="url(#${id}o${i})"><path d="${OUTER}" fill="${color}" stroke="${color}" stroke-width="${stroke}" opacity="${opacity}" filter="url(#${id}f${i})"${dy ? ` transform="translate(0 ${dy})"` : ""}/></g>`;
    });
    let lid = "";
    if (o.blink) {
      defs += `<mask id="${id}m" maskUnits="userSpaceOnUse" x="304" y="46" width="290" height="162"><rect x="304" y="46" width="290" height="162" fill="#fff"/>` +
        `<g transform="translate(0 127)"><rect x="340" y="0" width="218" height="60" fill="#000"/>` +
        `<path class="rv-up" d="M350.8,0C384,-31.5,417,-47.5,449,-47.5C481,-47.5,514,-31.5,547.2,0V6H350.8z" fill="#000"/>` +
        `<path class="rv-low" d="M350.8,0c33.3,31.5,66.3,47.5,98.2,47.5c32,0,65-16,98.2-47.5V-6H350.8z" fill="#fff"/></g></mask>`;
      lid = `<g class="rv-lid"><path d="${OPENING}" stroke="url(#${id}g)" stroke-width="1" mask="url(#${id}m)"/></g>`;
    }
    return `<svg class="rv-eye${o.blink ? " is-blinking" : ""}" xmlns="http://www.w3.org/2000/svg" width="${o.w}" height="${h}" viewBox="304 46 290 162" aria-hidden="true" focusable="false" shape-rendering="geometricPrecision" style="overflow:visible">` +
      `<defs>${defs}</defs>${halo}<g fill="url(#${id}g)"><path d="${LIDS}"/>` +
      `<circle class="rv-ball" cx="449" cy="127" r="39.1" style="transform:translateX(${dx}px)"/>${lid}</g></svg>`;
  }

  // The approved eye blinks 2.4 s and 9.6 s into every 16 s. `blinkIn` restarts that clock so the
  // next blink begins `ms` from now (the lab's "mid-blink" and the page's Blink now).
  function blinkIn(el, ms) {
    const parts = el.querySelectorAll(".rv-up, .rv-low, .rv-lid, .rv-s0, .rv-s1, .rv-s2");
    parts.forEach((p) => { p.style.animation = "none"; });
    void el.getBoundingClientRect();
    parts.forEach((p) => { p.style.animation = ""; p.style.animationDelay = (-(2400 - ms) / 1000) + "s"; });
  }

  // The glance, on an eye already drawn: the circle slides to the corner it looks at (or back to the
  // middle). The slide is the page's to time (.rv-ball has a transition); with none it is immediate.
  function look(el, dir) {
    const ball = el && el.querySelector(".rv-ball");
    if (ball) ball.style.transform = "translateX(" + (dir === "left" ? -SHIFT : dir === "right" ? SHIFT : 0) + "px)";
  }

  window.RVEye = { svg, blinkIn, look, RATIO, SHIFT, height: (w) => Math.round(w * RATIO * 100) / 100 };
})();
