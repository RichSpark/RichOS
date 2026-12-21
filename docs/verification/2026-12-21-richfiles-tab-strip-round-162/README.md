# RichFiles tab strip (round 162) on the real app, beside the round's design window

The CEO's order of 2026-12-21, as round 162 answers it (`richos-hq/design/mockups/rounds/round-162/`):
+ always visible, the wheel scrolls the tabs one per notch, no half-drawn tab at rest with "‹ N" / "N ›"
counts, the selected tab always wholly visible, tabs dragged into a new order.

Each picture puts round 162's design window (left) beside standalone RichFiles in the test VM (right),
in the same state, at the same scale (1 CSS px = 1 guest px), the app window cropped to the design
window's 486 px height. Light is the app's Daybreak theme, dark its Sovereign theme.

| State | How both got there |
|---|---|
| wide-8 | His eight tabs, "gohighlevel" selected, a 1400 px window |
| narrow-8 | The same at 1000 px |
| narrow-14 | Six more tabs; "Podcast edits" (the last) selected, as Command-T selects each new tab |
| narrow-14-wheel | Three mouse-wheel notches toward the first tab: "Podcast edits" held at the right end |
| narrow-14-wheel-back | Three notches back |
| narrow-14-count | A press on the left count |
| wide-14 | The window widened to 1400 px |
| wide-14-dragged | The left count pressed until nothing is hidden there, then "Desktop" dragged two places right |

The design side was captured with `richos/app/scripts/qa/mockup-shot.js` (`--click`, `--wheel`,
`--drag`), the app side by `richos/app/scripts/testvm/richfiles-tab-strip-walk.py`; `checks.txt` is
that walk's record. App pictures show the pointer where the walk left it (a hover tint, a tooltip).
