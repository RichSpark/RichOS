// MAKE A VIDEO, ANYWHERE IN THE APP (round 79; CEO 2026-11-15: "Get someone on Fable to build
// round 79.").
//
// His words for the feature: "When the user is not on the home page (and not on the splash
// screen), we need to add a "Make a video" button in the area shown here ... unlike on the home
// page, in this case there won't be an option for when recording stops. Because in that case, the
// user will always have to stop the recording. So, the idea here is: We let the user start a screen
// recording anywhere in the app. This will record whatever they want to record/show within the app."
//
// The design is `richos-hq/design/mockups/rounds/round-79`. THE AREA HE MARKED is the heading of
// the Settings panel, at its right end. The settings button is on every screen, so the button is
// one press away on every screen. The home screen keeps its own button (round 77,
// `home-video.js`) and this one is not there on it, nor on the opening curtain.
//
// WHAT IT IS. The home screen's recorder with one row less: the microphone off or on, the mouse
// pointer shown or hidden, "Start recording". Settings closes, a count of three, and RichOS is
// recorded while he uses it. He always stops it himself, so while it records the same button, red,
// with the time and "Stop", stands beside the settings button on every screen he goes to (and in
// the heading of Settings when he opens it). Then the sheet: the video playing, "Save video",
// "Record again", "Discard".
//
// ESCAPE DOES NOT STOP A RECORDING HERE. On the home screen it does; here he is showing the app,
// and Escape is one of the keys he shows it with (it closes sheets and panels). It still closes
// the choices and cancels the count.
//
// THE FILE IS REAL. The window is drawn on one canvas from where the page put every word, plate,
// line, icon and picture (the home screen's painter, made to walk the whole app, as the round's
// own recorder does), and that canvas is recorded with the webview's own recorder, with the
// microphone's sound added when he chose it. The recorder's own pieces (`rv-skip`) are never in
// the file.
// The native Output Git pane is composited in place. A focused RichCleaner or RichFiles window
// is composited over the main view.
// TEXT HE HIGHLIGHTS IS IN THE FILE (CEO 2026-11-15, on the round's mockup: "it was
// recording the mouse but not recording text highlights when I was highlighting the text with the
// mouse. I would expect the screen recording to record the text highlighting as well."): the
// highlight is drawn behind the words he selected, in the Mac's own highlight color, in the
// conversation and in a text box, on every line of it that shows.
//
// WHAT THE RECORDING DOES NOT SHOW (the CEO chose the redraw knowing it, 2026-11-15: "Keep the
// redraw with highlights"): gradients behind plates; the blinking text cursor; tooltips the Mac
// draws; a select's small arrow; a playing video; a PDF shown in the Output panel (its place is
// left as it is behind it); a picture the canvas may not read, which is every preview of a file
// in the Output panel (`richos-output://`, another place than the window's own: a quiet plate
// stands in); and a one-line field scrolled sideways, which is drawn from its start.
//
// "Save video" hands the file to the Mac's own save window (`home_video_save`).
//
// THE MICROPHONE, the icons, the mouse pointer drawn in the file and the save window are the home
// screen's own (`RichHomeVideo.parts`): one of each in the app.
//
// Everything on the screen is built with `textContent`.

"use strict";

window.RichVideoAnywhere = (function () {
  var P = window.RichHomeVideo && window.RichHomeVideo.parts;
  if (!P) return null;
  var make = P.make;
  var fmt = P.fmt;
  var clock = P.clock;
  var radius = P.radius;
  var plate = P.plate;
  var el = {};
  var wrap = null; // `.settings`, the settings button's own row
  var state = "idle"; // idle | choosing | count | rec | saving | sheet
  var opts = { pointer: true };
  var NS = "http://www.w3.org/2000/svg";
  /// The choices are open without Settings under them (see `openChoices`).
  var loose = false;

  var icon = function (kind) {
    return P.icon(kind, "rv-ico");
  };
  var level = function () {
    return P.level("rv-level");
  };
  var body = function () {
    return document.body;
  };
  var homeOpen = function () {
    return body().classList.contains("home-open");
  };

  // THE MICROPHONE (as on the home screen): asked for when he switches it on, held only while he
  // is choosing, counting or recording.
  var mic = P.microphone(
    function () {
      paintMic();
    },
    function () {
      return document.querySelectorAll(".rv-level");
    }
  );
  function paintMic() {
    body().classList.toggle("rv-mic-on", mic.state === "on");
    if (el.micSeg) el.micSeg.paint();
    if (el.micOn) el.micOn.querySelector("b").textContent = mic.state === "asking" ? "Asking…" : "On";
    if (el.micNote) el.micNote.hidden = mic.state !== "denied";
    mic.watch();
  }

  // ---------------------------------------------------------------------------------------------
  // THE FRAME PAINTER: the app, drawn on one canvas. The home screen's painter (`home-video.js`)
  // made to walk the whole page: plates and their edges, lines, words, icons, pictures, what a
  // field holds, the small drawn pieces of a switch or a radio (`::before`, `::after`), and every
  // canvas (the speckled ground, the home screen's picture). Anything marked `rv-skip` is the
  // recorder's own.
  // ---------------------------------------------------------------------------------------------
  var CLEAR = /^rgba\(0, 0, 0, 0\)$|^transparent$/;
  var NOT = { SCRIPT: 1, STYLE: 1, LINK: 1, TEMPLATE: 1, NOSCRIPT: 1, OPTION: 1, OPTGROUP: 1, HEAD: 1, VIDEO: 1, AUDIO: 1, IFRAME: 1 };
  var NEVER = { "home-grain": 1, "home-loading": 1 };
  var range = document.createRange();
  function shapePath(n) {
    var t = n.tagName.toLowerCase();
    var num = function (a) {
      return parseFloat(n.getAttribute(a)) || 0;
    };
    var p = new Path2D();
    if (t === "path") return n.getAttribute("d") ? new Path2D(n.getAttribute("d")) : null;
    if (t === "circle") p.arc(num("cx"), num("cy"), num("r"), 0, Math.PI * 2);
    else if (t === "ellipse") p.ellipse(num("cx"), num("cy"), num("rx"), num("ry"), 0, 0, Math.PI * 2);
    else if (t === "rect") {
      var rx = num("rx") || num("ry");
      if (rx && p.roundRect) p.roundRect(num("x"), num("y"), num("width"), num("height"), rx);
      else p.rect(num("x"), num("y"), num("width"), num("height"));
    } else if (t === "line") {
      p.moveTo(num("x1"), num("y1"));
      p.lineTo(num("x2"), num("y2"));
    } else if (t === "polyline" || t === "polygon") {
      var pts = (n.getAttribute("points") || "").trim().split(/[\s,]+/).map(Number);
      for (var i = 0; i + 1 < pts.length; i += 2) (i ? p.lineTo : p.moveTo).call(p, pts[i], pts[i + 1]);
      if (t === "polygon") p.closePath();
    } else return null;
    return p;
  }
  // A LAYER of the size of one small piece, for what has to be cut out before it is drawn. Answers its
  // context, with (0, 0) at the piece's own corner, in the window's measure.
  var layers = {};
  function layer(R, name, w, h) {
    var c = layers[name] || (layers[name] = document.createElement("canvas"));
    var k = R.cv.width / R.W;
    c.width = Math.max(1, Math.ceil(w * k)); // a new width empties it
    c.height = Math.max(1, Math.ceil(h * k));
    var lc = c.getContext("2d");
    lc.setTransform(k, 0, 0, k, 0, 0);
    return lc;
  }
  function drawLayer(cx, R, lc, x, y) {
    var k = R.cv.width / R.W;
    cx.drawImage(lc.canvas, x, y, lc.canvas.width / k, lc.canvas.height / k);
  }
  function paintShape(cx, n, p2, ps) {
    // `currentColor` is the shape's own ink, not the canvas's
    var ink = function (v) {
      return /^currentcolor$/i.test(v) ? ps.color : v;
    };
    if (ps.fill && ps.fill !== "none" && n.tagName.toLowerCase() !== "line") {
      cx.fillStyle = ink(ps.fill);
      cx.fill(p2, ps.fillRule === "evenodd" ? "evenodd" : "nonzero");
    }
    if (ps.stroke && ps.stroke !== "none") {
      cx.strokeStyle = ink(ps.stroke);
      cx.lineWidth = parseFloat(ps.strokeWidth) || 1;
      cx.lineCap = ps.strokeLinecap || "butt";
      cx.lineJoin = ps.strokeLinejoin || "miter";
      cx.stroke(p2);
    }
  }
  /// What a drawing's `mask` cuts out of a shape: the mask's black pieces (the gap between the two
  /// speech bubbles of Chats, the line down the bug's back).
  var BLACK = /^(#000(000)?|black|rgb\(0, 0, 0\))$/i;
  function cutMask(lc, id) {
    var mask = document.getElementById(id);
    lc.globalCompositeOperation = "destination-out";
    for (var c = mask && mask.firstElementChild; c; c = c.nextElementSibling) {
      var cs = getComputedStyle(c);
      var p = shapePath(c);
      if (!p) continue;
      if (BLACK.test(cs.fill)) lc.fill(p);
      if (BLACK.test(cs.stroke)) {
        lc.lineWidth = parseFloat(cs.strokeWidth) || 1;
        lc.lineJoin = cs.strokeLinejoin || "miter";
        lc.stroke(p);
      }
    }
  }
  function paintSvg(cx, e, alpha, R) {
    var r = e.getBoundingClientRect();
    if (!r.width || !r.height) return;
    cx.save();
    // a drawing is cut at its own box, as the page cuts it
    cx.beginPath();
    cx.rect(r.left, r.top, r.width, r.height);
    cx.clip();
    var shapes = e.querySelectorAll("path, circle, ellipse, rect, line, polyline, polygon");
    for (var i = 0; i < shapes.length; i++) {
      var n = shapes[i];
      // a mask's or a clip's own shapes are not drawn
      if (n.closest("defs, mask, clipPath, symbol")) continue;
      var ps = getComputedStyle(n);
      if (ps.display === "none" || ps.visibility !== "visible") continue;
      var p2 = shapePath(n);
      // where the page puts this shape: its own turns and scales, its groups', the drawing's box
      var m = n.getScreenCTM ? n.getScreenCTM() : null;
      if (!p2 || !m) continue;
      var op = parseFloat(ps.opacity);
      cx.save();
      cx.globalAlpha = alpha * (isNaN(op) ? 1 : op);
      var held = n.closest("[mask]");
      var cut = held && e.contains(held) ? /url\(["']?#([^"')]+)/.exec(held.getAttribute("mask")) : null;
      if (cut) {
        var lc = layer(R, "mask", r.width, r.height);
        lc.translate(-r.left, -r.top);
        lc.save();
        lc.transform(m.a, m.b, m.c, m.d, m.e, m.f);
        paintShape(lc, n, p2, ps);
        lc.restore();
        var g = held.getScreenCTM();
        lc.transform(g.a, g.b, g.c, g.d, g.e, g.f);
        cutMask(lc, cut[1]);
        drawLayer(cx, R, lc, r.left, r.top);
      } else {
        cx.transform(m.a, m.b, m.c, m.d, m.e, m.f);
        paintShape(cx, n, p2, ps);
      }
      cx.restore();
    }
    cx.restore();
  }
  // AN ICON DRAWN AS A MASK (RichScribe's, `richscribe-glyph.css`): the element's own color, showing
  // only where the drawing it carries is. Answers false for an element that is not one.
  var drawings = new Map();
  function paintMasked(cx, s, r, alpha, R) {
    var m = /^url\("(data:image\/svg.*)"\)$/s.exec(s.maskImage || s.webkitMaskImage || "");
    if (!m) return false;
    var img = drawings.get(m[1]);
    if (!img) {
      img = new Image();
      img.src = m[1].replace(/\\(.)/g, "$1");
      drawings.set(m[1], img);
    }
    if (!img.complete || !img.naturalWidth) return true;
    var lc = layer(R, "icon", r.width, r.height);
    var side = Math.min(r.width, r.height); // every such icon is square: `center / contain`
    lc.drawImage(img, (r.width - side) / 2, (r.height - side) / 2, side, side);
    lc.globalCompositeOperation = "source-in";
    lc.fillStyle = s.backgroundColor;
    lc.fillRect(0, 0, r.width, r.height);
    cx.globalAlpha = alpha;
    drawLayer(cx, R, lc, r.left, r.top);
    return true;
  }
  function setFont(cx, s) {
    cx.font = s.fontStyle + " " + s.fontWeight + " " + s.fontSize + " " + s.fontFamily;
  }
  // THE TEXT HE HAS HIGHLIGHTED, read once a frame: the range he selected on the page, and the
  // Mac's own highlight color (`Highlight`, read off a piece that is never shown, so it follows
  // the theme and the color he chose in System Settings).
  var tint = null;
  function selected() {
    var sel = window.getSelection ? window.getSelection() : null;
    var r = sel && sel.rangeCount && !sel.isCollapsed ? sel.getRangeAt(0) : null;
    var field = document.activeElement;
    if (!r && !(field && (field.tagName === "INPUT" || field.tagName === "TEXTAREA"))) return null;
    if (!tint) {
      tint = make("i", "rv-skip");
      tint.style.cssText = "display:none;background-color:Highlight";
      document.body.appendChild(tint);
    }
    return { range: r, color: getComputedStyle(tint).backgroundColor };
  }
  // WHERE A PIECE OF TEXT STANDS: its boxes on the page, without the empty ones. The Mac's own
  // webview answers for the first word after a line break with two boxes, the first an empty one
  // at the end of the line before; taken for the word's place, it cost every such line its first
  // letter and started the line a letter in (CEO 2026-11-17: "the second text line seems to be
  // adding one space in front of it"). And it gives letters of no size (the ones a long file name
  // leaves out, `rich-files.js`) a box a hundredth of a pixel wide and of no height.
  function boxes(rg) {
    var all = rg.getClientRects();
    var out = [];
    for (var i = 0; i < all.length; i++) if (all[i].width > 0 && all[i].height > 0) out.push(all[i]);
    return out;
  }
  function paintText(cx, node, s, alpha, R, ink) {
    var t = node.textContent;
    var hl = R.sel && R.sel.range;
    // the highlight, behind the words: the part of this piece of text that is inside what he selected
    if (hl && s.userSelect !== "none" && s.webkitUserSelect !== "none" && hl.intersectsNode(node)) {
      var from = node === hl.startContainer ? hl.startOffset : 0;
      var to = node === hl.endContainer ? hl.endOffset : t.length;
      if (to > from) {
        range.setStart(node, from);
        range.setEnd(node, to);
        var lit = range.getClientRects();
        cx.globalAlpha = alpha;
        cx.fillStyle = R.sel.color;
        for (var q = 0; q < lit.length; q++) if (lit[q].width > 0) cx.fillRect(lit[q].left, lit[q].top, lit[q].width, lit[q].height);
      }
    }
    if (!/\S/.test(t)) return;
    setFont(cx, s);
    cx.fillStyle = ink || s.color;
    cx.globalAlpha = alpha;
    var ls = parseFloat(s.letterSpacing) || 0;
    var native = "letterSpacing" in cx;
    if (native) cx.letterSpacing = ls + "px";
    var upper = s.textTransform === "uppercase";
    var re = /\S+/g;
    var m;
    var H = innerHeight;
    /// Letters that stand on one line, drawn where the page put the first of them.
    var run = function (a, b, rc) {
      if (!rc || rc.width === 0 || rc.bottom < 0 || rc.top > H) return;
      var w = upper ? t.slice(a, b).toUpperCase() : t.slice(a, b);
      var mt = cx.measureText(w);
      var fa = mt.fontBoundingBoxAscent || parseFloat(s.fontSize) * 0.8;
      var fd = mt.fontBoundingBoxDescent || parseFloat(s.fontSize) * 0.2;
      var y = rc.top + (rc.height - (fa + fd)) / 2 + fa;
      if (native || !ls) cx.fillText(w, rc.left, y);
      else {
        var x = rc.left;
        for (var i = 0; i < w.length; i++) {
          cx.fillText(w[i], x, y);
          x += cx.measureText(w[i]).width + ls;
        }
      }
    };
    while ((m = re.exec(t))) {
      var a = m.index;
      var b = a + m[0].length;
      range.setStart(node, a);
      range.setEnd(node, b);
      var rects = boxes(range);
      if (!rects.length) continue;
      if (rects.length === 1) {
        run(a, b, rects[0]);
        continue;
      }
      // A WORD THE PAGE BROKE OVER LINES (a long address, text with no spaces): each line's part
      // of it is drawn on its own line, found letter by letter.
      var at = a;
      var first = null;
      for (var c = a; c <= b; c++) {
        var cr = null;
        if (c < b) {
          range.setStart(node, c);
          range.setEnd(node, c + 1);
          cr = boxes(range)[0];
          if (!cr) continue;
        }
        if (first && (c === b || Math.abs(cr.top - first.top) > 1)) {
          run(at, c, first);
          first = null;
        }
        if (!first && cr) {
          first = cr;
          at = c;
        }
      }
    }
    if (native) cx.letterSpacing = "0px";
    // THE LINE UNDER A LINK, on each line of it that shows
    if (/underline/.test(s.textDecorationLine)) {
      range.selectNodeContents(node);
      var fm = cx.measureText("x");
      var thick = parseFloat(s.textDecorationThickness) || Math.max(1, parseFloat(s.fontSize) / 16);
      var gap = parseFloat(s.textUnderlineOffset) || thick;
      cx.fillStyle = CLEAR.test(s.textDecorationColor) ? cx.fillStyle : s.textDecorationColor;
      for (var ul of boxes(range)) {
        var fh = fm.fontBoundingBoxAscent + fm.fontBoundingBoxDescent;
        cx.fillRect(ul.left, Math.round(ul.top + (ul.height - fh) / 2 + fm.fontBoundingBoxAscent + gap), ul.width, thick);
      }
    }
  }
  // THE COLOR OF A PLACEHOLDER, read off its field (`--placeholder-ink`, `style.css`), where the app
  // says it for every placeholder it colors. It cannot be asked of the placeholder itself: the
  // Mac's own webview answers a question about `::placeholder` with the field's own color, and the
  // message box's placeholder, which the app paints clear under its two-line hint, was drawn in
  // full ink under that hint (CEO 2026-11-17: ""Talk to Rich" seems to be overlaying some other
  // text underneath"). A field that says nothing has the webview's own gray. "" is a placeholder
  // the app paints clear.
  function placeholderInk(s) {
    var v = s.getPropertyValue("--placeholder-ink").trim() || "darkgray";
    return /^transparent$/i.test(v) || CLEAR.test(v) ? "" : v;
  }
  // WHAT A BOX OF SEVERAL LINES HOLDS (the message box, Your instructions): every line of it that
  // shows, wrapped and scrolled as the box wraps and scrolls it, with what he highlighted in it.
  // The words of a text box cannot be asked where they stand, so the same words are laid out in a
  // piece of the page of the same width and face that is never seen, standing exactly where the
  // box's own words stand, and that piece is drawn as any other text is.
  var twin = null;
  var COPIED = ["fontStyle", "fontWeight", "fontSize", "fontFamily", "lineHeight", "letterSpacing", "wordSpacing", "textAlign", "textIndent", "textTransform", "tabSize", "paddingTop", "paddingRight", "paddingBottom", "paddingLeft", "borderTopWidth", "borderRightWidth", "borderBottomWidth", "borderLeftWidth"];
  function paintArea(cx, e, s, r, alpha, R) {
    var text = e.value;
    var faint = "";
    if (!text) {
      text = e.getAttribute("placeholder") || "";
      faint = placeholderInk(s);
      if (!faint) return; // a box whose own placeholder the app does not paint
    }
    if (!/\S/.test(text)) return;
    if (!twin) {
      twin = make("div", "rv-skip rv-twin", "", { "aria-hidden": "true" });
      document.body.appendChild(twin);
    }
    var bl = parseFloat(s.borderLeftWidth) || 0;
    var br = parseFloat(s.borderRightWidth) || 0;
    var bt = parseFloat(s.borderTopWidth) || 0;
    var bb = parseFloat(s.borderBottomWidth) || 0;
    for (var i = 0; i < COPIED.length; i++) if (twin.style[COPIED[i]] !== s[COPIED[i]]) twin.style[COPIED[i]] = s[COPIED[i]];
    twin.style.left = r.left + "px";
    twin.style.top = r.top - e.scrollTop + "px";
    twin.style.width = e.clientWidth + bl + br + "px";
    if (twin.textContent !== text) twin.textContent = text;
    var node = twin.firstChild;
    var sel = null;
    if (R.sel && !faint && e === document.activeElement && e.selectionEnd > e.selectionStart) {
      sel = { range: document.createRange(), color: R.sel.color };
      sel.range.setStart(node, Math.min(e.selectionStart, text.length));
      sel.range.setEnd(node, Math.min(e.selectionEnd, text.length));
    }
    cx.save();
    cx.beginPath();
    cx.rect(r.left + bl, r.top + bt, r.width - bl - br, r.height - bt - bb);
    cx.clip();
    paintText(cx, node, s, alpha, { sel: sel }, faint);
    cx.restore();
  }
  /// What a field of one line holds (or asks for), with what he highlighted in it.
  function paintField(cx, e, s, r, alpha, R) {
    var tag = e.tagName;
    if (tag === "TEXTAREA") return paintArea(cx, e, s, r, alpha, R);
    var type = (e.getAttribute("type") || "text").toLowerCase();
    var text = "";
    var faint = "";
    if (tag === "SELECT") text = e.selectedOptions && e.selectedOptions[0] ? e.selectedOptions[0].textContent : "";
    else if (tag === "TEXTAREA" || (tag === "INPUT" && /^(text|search|email|url|tel|number|password)$/.test(type))) {
      text = e.value;
      if (!text) {
        text = e.getAttribute("placeholder") || "";
        faint = placeholderInk(s);
        if (!faint) return; // a field whose own placeholder the app does not paint
      } else if (type === "password") text = text.replace(/./g, "•");
    } else return;
    text = text.split("\n")[0];
    if (!text.trim()) return;
    setFont(cx, s);
    var mt = cx.measureText(text);
    var fa = mt.fontBoundingBoxAscent || parseFloat(s.fontSize) * 0.8;
    var fd = mt.fontBoundingBoxDescent || parseFloat(s.fontSize) * 0.2;
    var bl = parseFloat(s.borderLeftWidth) || 0;
    var bt = parseFloat(s.borderTopWidth) || 0;
    var x = r.left + bl + (parseFloat(s.paddingLeft) || 0);
    var lh = parseFloat(s.lineHeight) || fa + fd;
    var y = tag === "TEXTAREA" ? r.top + bt + (parseFloat(s.paddingTop) || 0) + (lh - (fa + fd)) / 2 + fa : r.top + (r.height - (fa + fd)) / 2 + fa;
    cx.save();
    cx.beginPath();
    cx.rect(r.left, r.top, r.width, r.height);
    cx.clip();
    cx.globalAlpha = alpha;
    if (R.sel && !faint && e === document.activeElement && tag !== "SELECT" && type !== "password") {
      var a0 = Math.min(e.selectionStart || 0, text.length);
      var a1 = Math.min(e.selectionEnd || 0, text.length);
      if (a1 > a0) {
        cx.fillStyle = R.sel.color;
        cx.fillRect(x + cx.measureText(text.slice(0, a0)).width, y - fa, cx.measureText(text.slice(a0, a1)).width, fa + fd);
      }
    }
    cx.fillStyle = faint || s.color;
    cx.fillText(text, x, y);
    cx.restore();
  }
  /// The small drawn pieces: a switch's thumb, a radio's dot, a mark beside a row. Only the ones
  /// placed by `position: absolute` inside their own element, which is how the app draws them.
  var pseudoSeen = new WeakMap();
  function pseudoKinds(e, now) {
    var c = pseudoSeen.get(e);
    if (c && now - c.t < 400) return c.k;
    var k = [];
    ["::before", "::after"].forEach(function (which) {
      var ps = getComputedStyle(e, which);
      if (ps.content && ps.content !== "none" && ps.content !== "normal" && ps.display !== "none") k.push(which);
    });
    pseudoSeen.set(e, { t: now, k: k });
    return k;
  }
  function paintPseudo(cx, e, s, r, alpha, which, R) {
    var ps = getComputedStyle(e, which);
    if (ps.position !== "absolute" || s.position === "static" || ps.visibility !== "visible") return;
    var w = parseFloat(ps.width);
    var h = parseFloat(ps.height);
    if (!(w >= 0) || !(h >= 0)) return;
    var a = alpha * (parseFloat(ps.opacity) || 0);
    if (a < 0.012) return;
    var borders = SIDES.map(function (side) { return parseFloat(ps["border" + side + "Width"]) || 0; });
    var [bt, br, bb, bl] = borders;
    var padding = SIDES.map(function (side) { return parseFloat(ps["padding" + side]) || 0; });
    var [pt, pr, pb, pl] = padding;
    var contentBox = ps.boxSizing !== "border-box";
    var W = w + (contentBox ? bl + br + pl + pr : 0);
    var Hh = h + (contentBox ? bt + bb + pt + pb : 0);
    if (W <= 0 || Hh <= 0) return;
    var ox = r.left + (parseFloat(s.borderLeftWidth) || 0);
    var oy = r.top + (parseFloat(s.borderTopWidth) || 0);
    var iw = r.width - (parseFloat(s.borderLeftWidth) || 0) - (parseFloat(s.borderRightWidth) || 0);
    var ih = r.height - (parseFloat(s.borderTopWidth) || 0) - (parseFloat(s.borderBottomWidth) || 0);
    var x = ps.left !== "auto" ? ox + parseFloat(ps.left) : ps.right !== "auto" ? ox + iw - parseFloat(ps.right) - W : ox;
    var y = ps.top !== "auto" ? oy + parseFloat(ps.top) : ps.bottom !== "auto" ? oy + ih - parseFloat(ps.bottom) - Hh : oy;
    x += parseFloat(ps.marginLeft) || 0;
    y += parseFloat(ps.marginTop) || 0;
    cx.save();
    cx.translate(x, y);
    var tm = /^matrix\(([^)]+)\)$/.exec(ps.transform || "");
    if (tm) {
      var [tx, ty] = ps.transformOrigin.split(" ").map(parseFloat);
      cx.translate(tx, ty);
      cx.transform(...tm[1].split(",").map(Number));
      cx.translate(-tx, -ty);
    }
    // A pseudo-element can carry the tooltip's label as CSS text, as Settings does.
    var text = /^"([^"\\]+)"$/.exec(ps.content);
    var target = cx;
    var layer, k;
    if (text && a < 1) {
      // The chip and its label share one opacity during the CSS transition.
      layer = R.pseudoCanvas || (R.pseudoCanvas = document.createElement("canvas"));
      k = R.cv.width / R.W;
      layer.width = Math.ceil(k * W);
      layer.height = Math.ceil(k * Hh);
      cx = layer.getContext("2d");
      cx.setTransform(k, 0, 0, k, 0, 0);
    }
    var rad = radius(ps, W, Hh);
    cx.globalAlpha = layer ? 1 : a;
    if (!CLEAR.test(ps.backgroundColor)) {
      plate(cx, 0, 0, W, Hh, rad);
      cx.fillStyle = ps.backgroundColor;
      cx.fill();
    }
    var colors = SIDES.map(function (side) { return ps["border" + side + "Color"]; });
    if (bt > 0 && borders.every(function (width) { return width === bt; }) && colors.every(function (color) { return color === colors[0]; })) {
      plate(cx, bt / 2, bt / 2, W - bt, Hh - bt, Math.max(0, rad - bt / 2));
      cx.strokeStyle = colors[0];
      cx.lineWidth = bt;
      cx.stroke();
    } else if (borders.some(Boolean)) {
      // The edges meet at the corners of the padding box. A zero-sized box with
      // three borders (the nav tooltip's arrow) gives each edge a triangular face.
      var outer = [[0, 0], [W, 0], [W, Hh], [0, Hh]];
      var inner = [[bl, bt], [W - br, bt], [W - br, Hh - bb], [bl, Hh - bb]];
      for (var i = 0; i < borders.length; i++) {
        if (!borders[i] || CLEAR.test(colors[i])) continue;
        var next = (i + 1) % borders.length;
        cx.beginPath();
        cx.moveTo(...outer[i]);
        cx.lineTo(...outer[next]);
        cx.lineTo(...inner[next]);
        cx.lineTo(...inner[i]);
        cx.closePath();
        cx.fillStyle = colors[i];
        cx.fill();
      }
    }
    if (text) {
      setFont(cx, ps);
      if ("letterSpacing" in cx) cx.letterSpacing = ps.letterSpacing === "normal" ? "0px" : ps.letterSpacing;
      var mt = cx.measureText(text[1]);
      var fa = mt.fontBoundingBoxAscent || parseFloat(ps.fontSize) * 0.8;
      var fd = mt.fontBoundingBoxDescent || parseFloat(ps.fontSize) * 0.2;
      var height = Hh - bt - bb - pt - pb;
      cx.fillStyle = ps.color;
      cx.fillText(text[1], bl + pl, bt + pt + (height - fa - fd) / 2 + fa);
    }
    if (layer) {
      target.globalAlpha = a;
      target.drawImage(layer, 0, 0, layer.width / k, layer.height / k);
    }
    target.restore();
  }

  // A PICTURE THE CANVAS MAY READ is drawn as it is: every picture of the app's own is (its files
  // come from where the window itself comes from), and one carried in the page (`data:`, `blob:`).
  // One that would close the canvas to the recorder (a picture from another place; any picture
  // file when the page is opened from disk, as a test opens it) gets a quiet plate in its place.
  function readable(img) {
    if (!img.complete || !img.naturalWidth) return false;
    try {
      var u = new URL(img.currentSrc || img.src, location.href);
      if (u.protocol === "data:" || u.protocol === "blob:") return true;
      return u.protocol !== "file:" && u.protocol === location.protocol && u.host === location.host;
    } catch (e) {
      return false;
    }
  }
  var RING = /^(rgba?\([^)]+\)) 0px 0px 0px (\d+(?:\.\d+)?)px inset$/;
  var SHADOW = /^(\w+\([^)]+\)) (-?[\d.]+)px (-?[\d.]+)px ([\d.]+)px (-?[\d.]+)px$/;
  /// A plate's shadows, last first, as the page lays them: each the plate's own shape, grown or pulled
  /// in by its spread, moved and blurred. One that is not blurred is a ring round the plate.
  function paintShadows(cx, s, r, rad, R) {
    if (!s.boxShadow || s.boxShadow === "none") return;
    var all = s.boxShadow.split(/, (?![^(]*\))/);
    var k = R.cv.width / R.W;
    for (var i = all.length - 1; i >= 0; i--) {
      var sh = SHADOW.exec(all[i]); // one inside the plate (`inset`) is not one of these
      if (!sh || CLEAR.test(sh[1])) continue;
      var dx = parseFloat(sh[2]), dy = parseFloat(sh[3]), blur = parseFloat(sh[4]), grow = parseFloat(sh[5]);
      if (!blur && !dx && !dy) {
        if (!(grow > 0)) continue;
        plate(cx, r.left - grow / 2, r.top - grow / 2, r.width + grow, r.height + grow, rad ? rad + grow / 2 : 0);
        cx.strokeStyle = sh[1];
        cx.lineWidth = grow;
        cx.stroke();
      } else if (r.width > 30 && r.width + 2 * grow > 0 && r.height + 2 * grow > 0) {
        // the shape itself stands outside the picture, so only its shadow is drawn
        var away = 2 * R.W;
        cx.shadowColor = sh[1];
        cx.shadowOffsetX = (dx + away) * k;
        cx.shadowOffsetY = dy * k;
        cx.shadowBlur = blur * k;
        plate(cx, r.left - grow - away, r.top - grow, r.width + 2 * grow, r.height + 2 * grow, Math.max(0, rad + grow));
        cx.fillStyle = "#000";
        cx.fill();
        cx.shadowBlur = 0;
        cx.shadowOffsetX = 0;
        cx.shadowOffsetY = 0;
        cx.shadowColor = "transparent";
      }
    }
  }
  var SIDES = ["Top", "Right", "Bottom", "Left"];
  // A tooltip can paint over later DOM siblings or escape the app's clipping box.
  // Queue it in its enclosing paint layer, using the computed CSS z-index.
  function tooltipLayers() {
    var byOwner = new Map();
    var lifted = new Set();
    for (var e of document.querySelectorAll('[role="tooltip"], .swear-card')) {
      if (!e.getClientRects().length || e.closest(".rv-skip")) continue;
      var s = getComputedStyle(e);
      var z = Number(s.zIndex);
      if (!(z > 0) || (s.position !== "fixed" && s.position !== "absolute") ||
          s.visibility !== "visible" || Number(s.opacity) === 0) continue;
      var owner = e.parentElement;
      while (owner !== document.body) {
        var parent = getComputedStyle(owner);
        var clips = s.position === "absolute" && (parent.overflowX !== "visible" || parent.overflowY !== "visible");
        var stacks = (parent.position !== "static" && parent.zIndex !== "auto") ||
          parent.position === "fixed" || parent.position === "sticky" || Number(parent.opacity) < 1 ||
          parent.transform !== "none" || parent.filter !== "none" || parent.isolation === "isolate";
        if (clips || stacks) break;
        owner = owner.parentElement;
      }
      if (!byOwner.has(owner)) byOwner.set(owner, []);
      byOwner.get(owner).push({ e: e, z: z });
      lifted.add(e);
    }
    return { byOwner: byOwner, lifted: lifted };
  }

  /// How high the page lifts an element over its neighbors: 0 when it does not.
  function stacked(e) {
    var s = getComputedStyle(e);
    return s.position === "static" ? 0 : Number(s.zIndex) || 0; // "auto" is no number
  }
  function paintOrder(p, q) {
    if (p.z !== q.z) return p.z - q.z;
    if (p.e === q.e) return 0;
    return p.e.compareDocumentPosition(q.e) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1;
  }

  function paintTooltip(cx, e, alpha, R) {
    var opacity = Number(getComputedStyle(e).opacity);
    if (opacity === 1) {
      paintDom(cx, e, alpha, R, true);
      return;
    }
    // CSS fades the whole tooltip together. Fade the finished plate, text and
    // arrow as one image so the background cannot bleed through the text twice.
    var layer = R.tipCanvas;
    if (!layer) {
      layer = R.tipCanvas = document.createElement("canvas");
      layer.width = R.cv.width;
      layer.height = R.cv.height;
    }
    var lc = layer.getContext("2d");
    lc.resetTransform();
    lc.clearRect(0, 0, layer.width, layer.height);
    var k = R.cv.width / R.W;
    lc.setTransform(k, 0, 0, k, 0, 0);
    paintDom(lc, e, 1, R, true);
    cx.globalAlpha = alpha * opacity;
    cx.drawImage(layer, 0, 0, R.W, layer.height / k);
  }

  function paintDom(cx, e, alpha, R, tooltip) {
    if ((!tooltip && R.tips.lifted.has(e)) || NOT[e.tagName] || NEVER[e.id] || e.classList.contains("rv-skip")) return;
    var s = getComputedStyle(e);
    if (s.display === "none") return;
    var a = alpha * (tooltip ? 1 : Number(s.opacity));
    if (a < 0.012) return;
    var seen = s.visibility === "visible";
    var r = e.getBoundingClientRect();
    var W = R.W;
    var H = R.H;
    // a whole piece that is off the window (a scrolled-away message, a panel pushed aside)
    if (r.width > 0 && r.height > 0 && (r.bottom <= 0 || r.top >= H || r.right <= 0 || r.left >= W)) return;
    if (e.namespaceURI === NS) {
      if (seen && e.tagName.toLowerCase() === "svg") paintSvg(cx, e, a, R);
      return;
    }
    R.nodes++;
    var tag = e.tagName;
    if (tag === "CANVAS") {
      if (seen && r.width > 0 && e.width > 0) {
        cx.globalAlpha = a;
        try {
          cx.drawImage(e, r.left, r.top, r.width, r.height);
        } catch (err) {}
      }
      return;
    }
    if (e.id === "home-bg") {
      cx.globalAlpha = a;
      cx.drawImage(P.ground(W, H), 0, 0, W, H);
      return;
    }
    var rad = radius(s, r.width, r.height);
    if (seen && r.width > 0 && r.height > 0) {
      var bg = s.backgroundColor;
      cx.globalAlpha = a;
      paintShadows(cx, s, r, rad, R);
      if (!CLEAR.test(bg) && !paintMasked(cx, s, r, a, R)) {
        plate(cx, r.left, r.top, r.width, r.height, rad);
        cx.fillStyle = bg;
        cx.fill();
      }
      if (tag === "IMG") {
        if (readable(e)) {
          cx.save();
          plate(cx, r.left, r.top, r.width, r.height, rad);
          cx.clip();
          try {
            cx.drawImage(e, r.left, r.top, r.width, r.height);
          } catch (err) {}
          cx.restore();
        } else {
          plate(cx, r.left, r.top, r.width, r.height, rad);
          cx.globalAlpha = a * 0.28;
          cx.fillStyle = s.color;
          cx.fill();
          cx.globalAlpha = a;
        }
      }
      var bt = parseFloat(s.borderTopWidth) || 0;
      var same = s.borderTopWidth === s.borderRightWidth && s.borderTopWidth === s.borderBottomWidth && s.borderTopWidth === s.borderLeftWidth && s.borderTopColor === s.borderBottomColor && s.borderTopColor === s.borderLeftColor && s.borderTopColor === s.borderRightColor;
      if (same) {
        if (bt > 0 && s.borderTopStyle !== "none" && !CLEAR.test(s.borderTopColor)) {
          plate(cx, r.left + bt / 2, r.top + bt / 2, r.width - bt, r.height - bt, Math.max(0, rad - bt / 2));
          cx.strokeStyle = s.borderTopColor;
          cx.lineWidth = bt;
          cx.stroke();
        }
      } else {
        // a rule on one side: under a heading, beside a column
        for (var i = 0; i < 4; i++) {
          var sd = SIDES[i];
          var bw = parseFloat(s["border" + sd + "Width"]) || 0;
          var bc = s["border" + sd + "Color"];
          if (!(bw > 0) || s["border" + sd + "Style"] === "none" || CLEAR.test(bc)) continue;
          cx.fillStyle = bc;
          if (sd === "Top") cx.fillRect(r.left, r.top, r.width, bw);
          else if (sd === "Bottom") cx.fillRect(r.left, r.bottom - bw, r.width, bw);
          else if (sd === "Left") cx.fillRect(r.left, r.top, bw, r.height);
          else cx.fillRect(r.right - bw, r.top, bw, r.height);
        }
      }
      var ring = RING.exec(s.boxShadow || "");
      if (ring) {
        var rw = parseFloat(ring[2]);
        var inset = bt + rw / 2;
        plate(cx, r.left + inset, r.top + inset, r.width - 2 * inset, r.height - 2 * inset, Math.max(0, rad - inset));
        cx.strokeStyle = ring[1];
        cx.lineWidth = rw;
        cx.stroke();
      }
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") paintField(cx, e, s, r, a, R);
    }
    // the home screen draws its own soft plates with these pieces; there the legend's is drawn as
    // the home screen's own recorder draws it (`home-video.js`): a soft plate of the same ground
    var wasHome = R.inHome;
    if (e.id === "home") R.inHome = true;
    if (seen && e.id === "home-legend") {
      cx.globalAlpha = a * 0.9;
      cx.shadowColor = "rgba(12,19,34,0.9)";
      cx.shadowBlur = 34 * (R.cv.width / R.W);
      plate(cx, r.left, r.top, r.width, r.height, 18);
      cx.fillStyle = "#0c1322";
      cx.fill();
      cx.shadowBlur = 0;
      cx.shadowColor = "transparent";
    }
    var kinds = R.inHome ? [] : pseudoKinds(e, R.now);
    if (seen && kinds.indexOf("::before") >= 0) paintPseudo(cx, e, s, r, a, "::before", R);
    var clip = (s.overflowX !== "visible" || s.overflowY !== "visible") && r.width > 0 && r.height > 0 && e !== document.body;
    if (clip) {
      cx.save();
      plate(cx, r.left, r.top, r.width, r.height, rad);
      cx.clip();
    }
    // A CLOSED LIST (`<details>`) SHOWS ITS HEADING ONLY. What it holds still answers a place and
    // a size on the page in the Mac's own webview, and was drawn over what stands under it (CEO
    // 2026-11-17, Settings' "By month": "a transparent overlay appears with the text that's
    // normally hidden").
    var shut = tag === "DETAILS" && !e.open;
    // WHAT THE PAGE RAISES OVER ITS NEIGHBORS (a `z-index`) is painted after them: the navigation bar
    // over the shade of Customize sidebar, the row he drags over the other rows.
    var raised = [];
    if (tag !== "TEXTAREA" && tag !== "SELECT") {
      for (var c = e.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 3) {
          if (seen && !shut) paintText(cx, c, s, a, R);
        } else if (c.nodeType === 1 && (!shut || c.tagName === "SUMMARY")) {
          var z = c.namespaceURI === NS || R.tips.lifted.has(c) ? 0 : stacked(c);
          if (z > 0) raised.push({ e: c, z: z });
          else paintDom(cx, c, a, R);
        }
      }
      raised.sort(paintOrder);
      for (var up of raised) paintDom(cx, up.e, a, R);
    }
    if (seen && kinds.indexOf("::after") >= 0 && !clip) paintPseudo(cx, e, s, r, a, "::after", R);
    var tips = R.tips.byOwner.get(e);
    if (tips && !shut) {
      tips.sort(paintOrder);
      for (var tip of tips) paintTooltip(cx, tip.e, a, R);
    }
    if (clip) {
      cx.restore();
      if (seen && kinds.indexOf("::after") >= 0) paintPseudo(cx, e, s, r, a, "::after", R);
    }
    // the ring round the control the keyboard is on
    var ow = s.outlineStyle === "solid" ? parseFloat(s.outlineWidth) || 0 : 0;
    if (seen && ow > 0 && r.width > 0 && !CLEAR.test(s.outlineColor)) {
      var out = (parseFloat(s.outlineOffset) || 0) + ow / 2;
      plate(cx, r.left - out, r.top - out, r.width + 2 * out, r.height + 2 * out, Math.max(0, rad && rad + out));
      cx.globalAlpha = a;
      cx.strokeStyle = s.outlineColor;
      cx.lineWidth = ow;
      cx.stroke();
    }
    R.inHome = wasHome;
  }

  async function readWindowFrame(command, args, pane = false) {
    const data = new Uint8Array(await window.RichBridge.invoke(command, args));
    const header = pane ? 24 : 8;
    if (data.byteLength <= header) return null;
    // Two little-endian floats give the pointer relative to the image (NaN outside it).
    // An embedded pane also supplies its normalized placement within the viewport.
    const fields = new DataView(data.buffer, data.byteOffset, header);
    const read = (offset) => fields.getFloat32(offset, true);
    const image = new Image();
    const url = URL.createObjectURL(new Blob([data.subarray(header)], { type: pane ? "image/png" : "image/jpeg" }));
    try {
      image.src = url;
      await image.decode();
    } finally {
      URL.revokeObjectURL(url);
    }
    return { image, x: read(0), y: read(4), bounds: pane ? [read(8), read(12), read(16), read(20)] : null };
  }

  var gitRequest = false;
  function gitVisit() {
    return window.RichOutput?.recordingGitVisit() ?? null;
  }

  async function sampleGit(R) {
    const visit = gitVisit();
    if (R.gitVisit !== visit) {
      R.gitVisit = visit;
      R.gitImage = null;
      R.gitAsked = -Infinity;
    }
    if (visit === null || gitRequest || R.now - R.gitAsked < 100) return;
    gitRequest = true;
    R.gitAsked = R.now;
    try {
      const frame = await readWindowFrame("output_git_recording_frame", { recording: R.number }, true);
      if (frame && rec === R && visit === gitVisit()) R.gitImage = frame;
    } catch (_) {
      // Keep the last picture through a missed sample. A new or hidden pane clears it above.
    } finally {
      gitRequest = false;
    }
  }

  function paintGitPicture(cx, frame) {
    if (!frame) return null;
    const [left, top, width, height] = frame.bounds;
    const x = left * innerWidth, y = top * innerHeight;
    const w = width * innerWidth, h = height * innerHeight;
    cx.drawImage(frame.image, x, y, w, h);
    if (Number.isFinite(frame.x) && Number.isFinite(frame.y)) return [x + frame.x * w, y + frame.y * h];
    return null;
  }

  var cleanerFocused = false;
  var cleanerVisit = 0;
  var cleanerRequest = false;
  var recordingNumber = 0;
  function cleanerFocus(focused) {
    if (cleanerFocused === focused) return;
    cleanerFocused = focused;
    cleanerVisit++;
    if (!rec) return;
    rec.cleanerImage = null;
    rec.cleanerAsked = -Infinity;
    rec.schedule();
  }

  async function sampleCleaner(R) {
    if (!cleanerFocused || cleanerRequest || R.now - R.cleanerAsked < 100) return;
    const visit = cleanerVisit;
    cleanerRequest = true;
    R.cleanerAsked = R.now;
    try {
      const frame = await readWindowFrame("cleaner_recording_frame", { recording: R.number });
      if (rec === R && visit === cleanerVisit) R.cleanerImage = frame;
    } catch (_) {
      if (rec === R && visit === cleanerVisit) R.cleanerImage = null;
    } finally {
      cleanerRequest = false;
    }
  }

  var filesRequest = false;
  var filesVisit = 0;
  function filesFocusChanged() {
    filesVisit++;
    if (!rec) return;
    rec.filesImage = null;
    rec.filesAsked = -Infinity;
    rec.schedule();
  }

  async function sampleFiles(R) {
    if (document.hasFocus() || cleanerFocused || filesRequest || R.now - R.filesAsked < 100) return;
    const visit = filesVisit;
    filesRequest = true;
    R.filesAsked = R.now;
    try {
      const frame = await readWindowFrame("richfiles_recording_frame", {});
      if (rec === R && visit === filesVisit && !document.hasFocus()) R.filesImage = frame;
    } catch (_) {
      if (rec === R && visit === filesVisit) R.filesImage = null;
    } finally {
      filesRequest = false;
    }
  }

  function paintWindowPicture(cx, R, frame) {
    if (!frame) return;
    const { naturalWidth, naturalHeight } = frame.image;
    const scale = Math.min(960, R.W * 0.9, R.H * 0.9 * naturalWidth / naturalHeight) / naturalWidth;
    const w = naturalWidth * scale;
    const h = naturalHeight * scale;
    const x = (R.W - w) / 2;
    const y = (R.H - h) / 2;
    cx.save();
    cx.shadowColor = "rgba(0, 0, 0, 0.55)";
    cx.shadowBlur = 24;
    cx.drawImage(frame.image, x, y, w, h);
    cx.restore();
    if (R.pointer && Number.isFinite(frame.x) && Number.isFinite(frame.y)) {
      P.paintPointer(cx, x + frame.x * w, y + frame.y * h);
    }
  }

  function paintFrame(R) {
    var cx = R.cx;
    var k = R.cv.width / R.W;
    cx.setTransform(1, 0, 0, 1, 0, 0);
    cx.globalAlpha = 1;
    cx.imageSmoothingQuality = "high"; // an app icon made smaller keeps its smooth edge
    var ground = getComputedStyle(document.documentElement).getPropertyValue("--ground").trim() || "#0c1322";
    cx.fillStyle = ground;
    cx.fillRect(0, 0, R.cv.width, R.cv.height);
    cx.setTransform(k, 0, 0, k, 0, 0);
    R.now = performance.now();
    R.nodes = 0;
    R.inHome = false;
    R.sel = selected();
    R.tips = tooltipLayers();
    sampleGit(R);
    sampleCleaner(R);
    sampleFiles(R);
    // what stands on the page itself, lowest first (the order the window stacks it in)
    var tops = (R.tips.byOwner.get(document.body) || []).map(function (tip) {
      return { e: tip.e, z: tip.z, tooltip: true };
    });
    for (var c = document.body.firstElementChild; c; c = c.nextElementSibling) {
      if (!R.tips.lifted.has(c)) tops.push({ e: c, z: Number(getComputedStyle(c).zIndex) || 0 });
    }
    tops.sort(paintOrder);
    var bs = getComputedStyle(document.body);
    if (!CLEAR.test(bs.backgroundColor)) {
      cx.fillStyle = bs.backgroundColor;
      cx.fillRect(0, 0, R.W, R.H);
    }
    for (var j = 0; j < tops.length; j++) {
      var layer = tops[j];
      if (layer.tooltip) paintTooltip(cx, layer.e, 1, R);
      else paintDom(cx, layer.e, 1, R);
    }
    cx.globalAlpha = 1;
    const gitPointer = paintGitPicture(cx, R.gitImage);
    if (cleanerFocused) paintWindowPicture(cx, R, R.cleanerImage);
    else if (!document.hasFocus() && R.filesImage) paintWindowPicture(cx, R, R.filesImage);
    else if (R.pointer && gitPointer) P.paintPointer(cx, ...gitPointer);
    else if (R.pointer && ptr.inside && !ptr.own) P.paintPointer(cx, ptr.x, ptr.y);
  }

  // THE MOUSE POINTER, drawn in the file when he chose it; not while it is on the recorder's own
  // pieces, which are not in the file either.
  var ptr = { x: 0, y: 0, inside: false, own: true };
  window.addEventListener(
    "pointermove",
    function (e) {
      ptr.x = e.clientX;
      ptr.y = e.clientY;
      ptr.inside = true;
      ptr.own = !!(e.target && e.target.closest && e.target.closest(".rv-skip"));
    },
    true
  );
  document.documentElement.addEventListener("pointerleave", function () {
    ptr.inside = false;
  });

  // ---------------------------------------------------------------------------------------------
  // THE RECORDER. A frame is painted as often as painting leaves the page room to answer him: no
  // more than 30 times a second (33 ms apart), and never taking more than about half of the time
  // between frames (the gap is 2.2 times what the last frames cost to paint, 125 ms at the most:
  // 8 frames a second on the heaviest screen).
  // ---------------------------------------------------------------------------------------------
  var rec = null;
  var preferWebm = false;
  function recordingMime() {
    // A container being advertised does not mean WebKit can produce its picture.
    if (preferWebm && window.MediaRecorder?.isTypeSupported("video/webm")) return "video/webm";
    return P.mimeType();
  }
  function setTime(t) {
    if (el.pillTime.textContent !== t) {
      el.pillTime.textContent = t;
      el.makeTime.textContent = t;
    }
  }
  function recStart() {
    var W = innerWidth;
    var H = innerHeight;
    // the window as it is, sharp on a Retina screen, never wider than 1,920
    var k = Math.max(1, Math.min(window.devicePixelRatio || 1, 1920 / W));
    var cv = document.createElement("canvas");
    cv.width = P.even(W * k);
    cv.height = P.even(H * k);
    // in the page, unseen: the words on it are then smoothed as the page smooths its own
    cv.className = "rv-skip rv-canvas";
    cv.setAttribute("aria-hidden", "true");
    document.body.appendChild(cv);
    var R = (rec = { cv: cv, cx: cv.getContext("2d", { alpha: false }), W: W, H: H, chunks: [], t0: performance.now(), last: 0, gap: 33, cost: 0, raf: 0, timer: 0, frames: 0, nodes: 0, now: 0, inHome: false, sel: null, voice: !!mic.stream, tone: !!mic.stream && mic.tone, pointer: opts.pointer, tape: null, mime: recordingMime() });
    R.number = ++recordingNumber;
    R.cleanerAsked = -Infinity;
    R.filesAsked = -Infinity;
    paintFrame(R);
    try {
      var tracks = cv.captureStream(30).getVideoTracks();
      if (mic.stream) tracks = tracks.concat(mic.stream.getAudioTracks());
      // asked for once a second while it records, never left alone until Stop (`home-video.js`, `tape`)
      R.tape = P.tape(tracks, R.mime);
    } catch (e) {
      R.tape = null; // no recorder in this webview: the sheet says so
    }
    var frame = function (now) {
      if (rec !== R) return;
      if (now - R.last >= R.gap - 2) {
        R.last = now;
        var t = performance.now();
        paintFrame(R);
        var took = performance.now() - t;
        R.cost += (took - R.cost) * 0.2;
        R.gap = Math.max(33, Math.min(125, R.cost * 2.2));
        R.frames++;
      }
      setTime(clock(now - R.t0));
      again();
    };
    // LAST IN EVERY FRAME. The home screen's picture is drawn fresh each frame and can only be
    // copied in the frame it was drawn in, after it was drawn. Asked for from a timer, this one's
    // turn always comes after the turns already waiting, the picture's among them.
    var again = function () {
      // A tool window can cover the main window. Its frames don't depend on
      // a browser animation frame in the window behind it.
      if (cleanerFocused || !document.hasFocus()) {
        R.timer = setTimeout(() => frame(performance.now()), R.gap);
        return;
      }
      R.timer = setTimeout(function () {
        if (rec === R) R.raf = requestAnimationFrame(frame);
      }, 0);
    };
    R.schedule = function () {
      cancelAnimationFrame(R.raf);
      clearTimeout(R.timer);
      again();
    };
    again();
  }
  function recStop() {
    var R = rec;
    rec = null;
    if (!R) return Promise.resolve(null);
    cancelAnimationFrame(R.raf);
    clearTimeout(R.timer);
    R.cv.remove();
    if (twin) twin.remove();
    twin = null;
    var out = { ms: performance.now() - R.t0, w: R.cv.width, h: R.cv.height, voice: R.voice, tone: R.tone, pointer: R.pointer, mime: R.mime, blob: null, frames: R.frames, cost: R.cost, nodes: R.nodes, at: new Date() };
    if (!R.tape) return Promise.resolve(out);
    return R.tape.stop().then(function (how) {
      out.ended = how; // "stopped" is a whole file
      out.blob = new Blob(R.tape.chunks, { type: (R.mime || "video/webm").split(";")[0] });
      return out;
    });
  }

  // ---------------------------------------------------------------------------------------------
  // THE COUNT: three, two, one, 0.8 s each. Never in the file: recording starts after it.
  // ---------------------------------------------------------------------------------------------
  var timers = [];
  function later(ms, fn) {
    var t = setTimeout(function () {
      timers.splice(timers.indexOf(t), 1);
      fn();
    }, ms);
    timers.push(t);
  }
  function clearTimers() {
    timers.forEach(clearTimeout);
    timers = [];
  }
  function count(then) {
    state = "count";
    paintState();
    el.count.classList.add("on");
    var n = 3;
    var step = function () {
      if (n === 0) {
        el.count.classList.remove("on");
        return then();
      }
      el.countN.textContent = String(n);
      el.countN.classList.remove("beat");
      void el.countN.offsetWidth;
      el.countN.classList.add("beat");
      n--;
      later(800, step);
    };
    step();
  }
  function cancelCount() {
    clearTimers();
    el.count.classList.remove("on");
  }

  // ---------------------------------------------------------------------------------------------
  // RECORDING, START TO SHEET
  // ---------------------------------------------------------------------------------------------
  function begin() {
    state = "count"; // before the choices close, so the microphone is kept
    closePanel();
    // Settings closes: the video is of the app, and he opens whatever he wants to show
    if (window.RichSettings) window.RichSettings.close();
    count(function () {
      state = "rec";
      paintState();
      later(60, recStart);
    });
  }
  function finish() {
    if (state !== "rec") return;
    state = "saving"; // the file is being closed; the sheet opens when it is whole
    clearTimers();
    recStop().then(function (out) {
      paintState();
      // stopped in the moment between the count and the first frame: there is nothing to show
      if (!out) return void rest();
      openSheet(out);
    });
  }

  // ---------------------------------------------------------------------------------------------
  // THE SHEET: the video he just made, playing, and what to do with it.
  // ---------------------------------------------------------------------------------------------
  var shot = null;
  var stale = null;
  /// "RichOS-2026-11-15-at-14.32.07.mp4": when it was made, as the Mac names its own recordings.
  function fileName(out) {
    var d = out.at;
    var two = function (n) {
      return String(n).padStart(2, "0");
    };
    var ext = out.mime && out.mime.indexOf("mp4") >= 0 ? "mp4" : "webm";
    return "RichOS-" + d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate()) + "-at-" + two(d.getHours()) + "." + two(d.getMinutes()) + "." + two(d.getSeconds()) + "." + ext;
  }
  function openSheet(out) {
    if (stale) URL.revokeObjectURL(stale);
    stale = null;
    shot = out;
    state = "sheet";
    mic.stop();
    // Stop pressed in the heading of Settings: Settings closes, or the sheet would open under it
    // (the settings button and its panel stand above every overlay, this sheet among them)
    if (window.RichSettings) window.RichSettings.close();
    var parts = [clock(out.ms), out.voice ? "with your voice" : "no sound", out.pointer ? "with the mouse pointer" : "no mouse pointer", fmt(out.w) + " × " + fmt(out.h)];
    if (out.blob) parts.push((out.blob.size / 1048576).toFixed(1) + " MB");
    el.sheetMeta.textContent = parts.join(" · ");
    el.sheetSaved.hidden = true;
    el.sheetSave.hidden = false;
    el.sheetSave.disabled = false;
    el.sheetDiscard.textContent = "Discard";
    el.video.style.aspectRatio = out.w + " / " + out.h;
    if (out.blob && out.blob.size) {
      P.rememberVideoChoices(out);
      el.video.src = shot.url = URL.createObjectURL(out.blob);
      // with the made-up microphone the sheet never plays sound: a check must stay silent on a Mac
      el.video.muted = !out.voice || out.tone;
      // it plays at once; where a window may not start a video with sound by itself, it stands on
      // its last second instead of its first
      var pl = el.video.play();
      if (pl && pl.catch)
        pl.catch(function () {
          if (shot === out) el.video.currentTime = Math.max(0, out.ms / 1000 - 1);
        });
      el.sheetNone.hidden = true;
      el.video.hidden = false;
    } else {
      el.video.hidden = true;
      el.sheetNone.hidden = false;
      el.sheetSave.hidden = true;
    }
    el.sheet.hidden = false;
    paintState();
    (el.sheetSave.hidden ? el.sheetAgain : el.sheetSave).focus();
  }
  function closeSheet(again) {
    if (el.sheet.hidden) return;
    el.sheet.hidden = true;
    try {
      el.video.pause();
      el.video.removeAttribute("src");
      el.video.load();
    } catch (e) {}
    // the file is let go when the next one is made, not here: the player may still be reading it
    if (shot && shot.url) stale = shot.url;
    shot = null;
    rest();
    if (again) openChoices(); // the choices again, as he left them
  }
  /// "Save video": the Mac's own save window (`home_video_save`), then where it went. His Cancel
  /// in that window changes nothing on the sheet.
  function save() {
    var out = shot;
    if (!out || !out.blob || !window.RichBridge || el.sheetSave.disabled) return;
    el.sheetSave.disabled = true;
    el.sheetSaved.hidden = true;
    var said = function (text) {
      if (shot !== out) return;
      el.sheetSaved.textContent = text;
      el.sheetSaved.hidden = false;
    };
    P.handOver(out.blob, fileName(out)).then(
      function (answer) {
        if (shot !== out) return;
        el.sheetSave.disabled = false;
        if (!answer || answer.saved !== true) return;
        said("Saved to " + answer.folder + " as " + answer.name);
        el.sheetSave.hidden = true;
        el.sheetDiscard.textContent = "Done";
        el.sheetDiscard.focus();
      },
      function (error) {
        if (shot !== out) return;
        el.sheetSave.disabled = false;
        said(typeof error === "string" && error ? error : "The video could not be saved there. Choose another folder.");
      }
    );
  }

  // ---------------------------------------------------------------------------------------------
  // BUILDING IT
  // ---------------------------------------------------------------------------------------------
  function seg(items, get, set) {
    var g = make("div", "rv-seg", "", { role: "group" });
    items.forEach(function (it) {
      var b = make("button", "", "", { type: "button" });
      b.appendChild(make("b", "", it.label));
      b.addEventListener("click", function () {
        if (state !== "choosing") return;
        set(it.key);
        g.paint();
      });
      it.b = b;
      g.appendChild(b);
    });
    g.paint = function () {
      items.forEach(function (it) {
        it.b.setAttribute("aria-pressed", String(get() === it.key));
      });
    };
    g.items = items;
    g.paint();
    return g;
  }
  function row(kind, label, group, extra) {
    var r = make("div", "rv-row");
    var l = make("div", "lab");
    l.appendChild(icon(kind));
    l.appendChild(make("span", "", label));
    if (extra) l.appendChild(extra);
    r.appendChild(l);
    group.setAttribute("aria-label", label);
    r.appendChild(group);
    return r;
  }
  /// One button, in two places: `make` in the heading of Settings, `pill` beside the settings
  /// button while it counts and records.
  function button(cls, id) {
    var b = make("button", cls + " rv-skip", "", { type: "button" });
    b.id = id;
    return b;
  }
  function build() {
    el.make = button("rv-make", "video-anywhere");
    el.make.setAttribute("aria-haspopup", "dialog");
    el.make.setAttribute("aria-expanded", "false");
    el.make.appendChild(icon("video"));
    el.make.appendChild(make("span", "rv-light", "", { "aria-hidden": "true" }));
    el.makeTime = make("span", "rv-time", "");
    el.make.appendChild(el.makeTime);
    el.makeWord = make("span", "w", "Make a video");
    el.make.appendChild(el.makeWord);
    el.make.appendChild(level());
    el.make.addEventListener("click", press);

    el.pill = button("rv-pill", "video-anywhere-stop");
    el.pill.appendChild(make("span", "rv-light", "", { "aria-hidden": "true" }));
    el.pillTime = make("span", "rv-time", "");
    el.pill.appendChild(el.pillTime);
    el.pillWord = make("span", "w", "Stop");
    el.pill.appendChild(el.pillWord);
    el.pill.appendChild(level());
    el.pill.addEventListener("click", press);

    // Escape closes the choices and the sheet (`main.js`, `data-dismiss`; the key is taken at the
    // foot of this file first, so each closes by its own way).
    el.panel = make("div", "rv-panel rv-skip", "", { id: "video-anywhere-choices", role: "dialog", "aria-label": "Make a video", "data-dismiss": "escape" });
    el.panel.hidden = true;
    el.micSeg = seg(
      [
        { key: "off", label: "Off" },
        { key: "on", label: "On" },
      ],
      function () {
        return mic.state === "on" ? "on" : "off";
      },
      function (k) {
        if (k === "on") mic.start();
        else mic.stop();
      }
    );
    el.micOn = el.micSeg.items[1].b;
    el.panel.appendChild(row("mic", "Microphone", el.micSeg, level()));
    el.micNote = make("p", "rv-mic-note", P.DENIED);
    el.micNote.hidden = true;
    el.panel.appendChild(el.micNote);
    el.pointerSeg = seg(
      [
        { key: "shown", label: "Shown" },
        { key: "hidden", label: "Hidden" },
      ],
      function () {
        return opts.pointer ? "shown" : "hidden";
      },
      function (k) {
        opts.pointer = k === "shown";
      }
    );
    el.panel.appendChild(row("pointer", "Mouse pointer", el.pointerSeg));
    el.panel.appendChild(make("p", "says", "RichOS is recorded while you use it, on every screen you go to, until you press Stop."));
    el.go = make("button", "rv-main rv-go", "Start recording", { type: "button" });
    el.panel.appendChild(el.go);
    el.go.addEventListener("click", function () {
      if (state === "choosing" && mic.state !== "asking") begin();
    });

    el.count = make("div", "rv-count rv-skip", "", { role: "status" });
    el.countN = make("div", "n", "3");
    el.count.appendChild(el.countN);
    var cl = make("div", "l");
    cl.appendChild(make("span", "plain", "Recording starts"));
    var cm = make("span", "voice");
    cm.appendChild(icon("mic"));
    cm.appendChild(document.createTextNode("Your microphone is on"));
    cm.appendChild(level());
    cl.appendChild(cm);
    el.count.appendChild(cl);
    document.body.appendChild(el.count);

    // Not `aria-modal`, as on the home screen's sheet (`home-video.js`).
    el.sheet = make("div", "rv-sheet rv-skip", "", { id: "video-anywhere-sheet", role: "dialog", "aria-label": "Your video", "data-dismiss": "escape" });
    el.sheet.hidden = true;
    var card = make("div", "card");
    el.video = make("video", "", "", { controls: "", loop: "", playsinline: "" });
    card.appendChild(el.video);
    el.sheetNone = make("p", "none", "This Mac could not record the window, so there is no file to play here.");
    el.sheetNone.hidden = true;
    card.appendChild(el.sheetNone);
    var side = make("div", "side");
    side.appendChild(make("h2", "", "Your video"));
    el.sheetMeta = make("p", "meta");
    side.appendChild(el.sheetMeta);
    el.sheetSaved = make("p", "saved", "", { role: "status" });
    el.sheetSaved.hidden = true;
    side.appendChild(el.sheetSaved);
    var rw = make("div", "row");
    el.sheetSave = make("button", "rv-main", "Save video", { type: "button" });
    el.sheetAgain = make("button", "rv-plain", "Record again", { type: "button" });
    el.sheetDiscard = make("button", "rv-plain", "Discard", { type: "button" });
    rw.appendChild(el.sheetSave);
    rw.appendChild(el.sheetAgain);
    rw.appendChild(el.sheetDiscard);
    side.appendChild(rw);
    card.appendChild(side);
    el.sheet.appendChild(card);
    document.body.appendChild(el.sheet);
    el.sheetSave.addEventListener("click", save);
    el.sheetAgain.addEventListener("click", function () {
      closeSheet(true);
    });
    el.sheetDiscard.addEventListener("click", function () {
      closeSheet(false);
    });
  }
  function press() {
    if (state === "idle") openPanel();
    else if (state === "choosing") closePanel();
    else if (state === "rec") finish();
    else if (state === "count") {
      const draft = { pointer: opts.pointer, voice: mic.state === "on" };
      cancelCount();
      rest();
      openChoices(draft);
    }
  }

  // ---------------------------------------------------------------------------------------------
  // WHERE IT STANDS: the heading of Settings. The panel is built again whenever something in it
  // changes (`settings-button.js`, `rebuild`), so the button is put back each time.
  // ---------------------------------------------------------------------------------------------
  function menu() {
    return wrap ? wrap.querySelector(".setmenu") : null;
  }
  function place() {
    if (!wrap) return;
    var m = menu();
    var head = m ? m.querySelector(".sm-head") : null;
    if (head && el.make.parentNode !== head) head.appendChild(el.make);
    if (el.pill.parentNode !== wrap) wrap.insertBefore(el.pill, wrap.firstChild);
    if (el.panel.parentNode !== wrap) wrap.appendChild(el.panel);
    // the choices belong to an open Settings panel
    if (state === "choosing" && !loose && (!m || m.hidden)) closePanel();
  }
  /// The choices hang 8px under their button, flush with its right end (under the settings button
  /// when they are open without Settings).
  function seat() {
    if (!el.panel || el.panel.hidden) return;
    var r = (loose ? wrap : el.make).getBoundingClientRect();
    el.panel.style.top = Math.round(r.bottom + 8) + "px";
    el.panel.style.right = Math.max(8, Math.round(innerWidth - r.right)) + "px";
  }
  function openPanel(choices = P.readVideoChoices()) {
    state = "choosing";
    opts.pointer = choices.pointer;
    el.pointerSeg.paint();
    if (choices.voice) mic.start();
    paintMic();
    el.panel.hidden = false;
    seat();
    paintState();
    el.go.focus({ preventScroll: true });
  }
  /// From anywhere (the sheet's "Record again", the count's "Cancel"): Settings, then the choices.
  function openChoices(draft) {
    if (homeOpen()) {
      // on the home screen the choices are the home screen's own (round 77): its button opens them
      var own = document.getElementById("home-video");
      if (own && own.getClientRects().length) {
        if (own.getAttribute("aria-expanded") !== "true") own.click();
        return;
      }
      // a home screen that has no button of its own yet (no memory of his): these choices, under
      // the settings button, so "Record again" is never a press that does nothing
      loose = true;
      return void openPanel(draft);
    }
    if (!window.RichSettings) return;
    window.RichSettings.openMenu();
    place();
    requestAnimationFrame(function () {
      place();
      if (state === "idle" && el.make.isConnected) openPanel(draft);
    });
  }
  function closePanel() {
    if (el.panel.hidden) return false;
    el.panel.hidden = true;
    loose = false;
    if (state === "choosing") rest();
    else paintState();
    return true;
  }
  /// Back to the button alone: the microphone is let go.
  function rest() {
    state = "idle";
    mic.stop();
    paintState();
  }
  function paintState() {
    var going = state === "rec";
    var counting = state === "count";
    body().classList.toggle("rv-busy", going || counting);
    body().classList.toggle("rv-rec", going);
    el.make.classList.toggle("going", going);
    el.pill.classList.toggle("going", going);
    el.make.setAttribute("aria-expanded", String(state === "choosing"));
    var word = going ? "Stop" : counting ? "Cancel" : "Make a video";
    el.makeWord.textContent = word;
    el.pillWord.textContent = going ? "Stop" : "Cancel";
    el.make.setAttribute("aria-label", going ? "Stop recording" : word);
    el.pill.setAttribute("aria-label", going ? "Stop recording" : "Cancel");
    if (!going) {
      el.makeTime.textContent = "";
      el.pillTime.textContent = "";
    }
  }

  // Escape goes one step back out of the choices, the count and the sheet. It does NOT stop a
  // recording: he is showing the app, and Escape is one of the keys he shows it with. On the
  // window, in the capture phase, so it is taken before Settings closes on the same key.
  //
  // SPACE ON THE SHEET'S PLAYER PLAYS AND PAUSES IT, as on the home screen's sheet
  // (`home-video.js`): the home screen opens Talk to Rich on Space, and this sheet stands on the
  // home screen when a recording is stopped there.
  window.addEventListener(
    "keydown",
    function (e) {
      if (!el.make) return;
      if ((e.key === " " || e.key === "Spacebar") && state === "sheet" && e.target === el.video) {
        if (e.metaKey || e.ctrlKey || e.altKey) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (e.repeat) return;
        try {
          if (el.video.paused) {
            var pl = el.video.play();
            if (pl && pl.catch) pl.catch(function () {});
          } else el.video.pause();
        } catch (err) {}
        return;
      }
      if (e.key !== "Escape") return;
      var took = true;
      if (state === "sheet") closeSheet(false);
      else if (state === "choosing") {
        closePanel();
        if (el.make.isConnected && el.make.getClientRects().length) el.make.focus({ preventScroll: true });
      } else if (state === "count") {
        cancelCount();
        rest();
      } else took = false;
      if (took) {
        e.preventDefault();
        e.stopImmediatePropagation();
      }
    },
    true
  );
  document.addEventListener(
    "pointerdown",
    function (e) {
      if (el.panel && state === "choosing" && !el.panel.contains(e.target) && !el.make.contains(e.target)) closePanel();
    },
    true
  );
  window.addEventListener("resize", seat);

  function init() {
    wrap = document.querySelector(".settings");
    if (!wrap) return void setTimeout(init, 50);
    build();
    place();
    paintMic();
    paintState();
    window.RichBridge.invoke("video_anywhere_prefer_webm", {}).then(value => { preferWebm = value === true; }).catch(() => {});
    new MutationObserver(place).observe(wrap, { childList: true, subtree: true, attributes: true, attributeFilter: ["hidden"] });
    // the choices stay under their button while Settings rises into place or is scrolled
    wrap.addEventListener("scroll", seat, true);
    wrap.addEventListener("animationend", seat, true);
    window.addEventListener("focus", filesFocusChanged);
    window.addEventListener("blur", filesFocusChanged);
    window.RichBridge.listen("rich://cleaner-recording-focus", ({ payload }) => cleanerFocus(payload === true)).catch(() => {});
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init);
  else init();

  return {
    state: function () {
      return { state: state, mic: mic.state, pointer: opts.pointer, frames: rec ? rec.frames : shot ? shot.frames : 0, cost: rec ? rec.cost : shot ? shot.cost : 0, nodes: rec ? rec.nodes : shot ? shot.nodes : 0, ended: shot ? shot.ended || null : null, saved: !!(el.sheetSaved && !el.sheetSaved.hidden && el.sheetSave.hidden) };
    },
  };
})();
