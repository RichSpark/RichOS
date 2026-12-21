# RichFiles tab strip: the handover review's two fixes on the real app

Review `rv-20261221T154553Z-fdf65a11-4635` found two things in the round 162 tab strip that a user hits
in normal use: a hidden tab that no wheel, swipe or count could bring into a narrow window. A quick drag
dropped back into its old slot. This walk ran on the signed standalone build of this branch (app code
at `01a8933de`) in the test VM, muted, on fixture folders, light (Daybreak) and dark (Sovereign):
`checks.txt` is its record, 113 checks and 0 failed.

| Picture | What it shows |
|---|---|
| 01 / 03 | The 720 px window at 150% text with three long names, the first selected, after one wheel notch: the second tab is drawn whole (its name cut short, close button and all), one tab counted on each side. |
| 02 / 04 | After "2026-12-12_2" was dragged one place left and let go the moment it passed Desktop's middle, with no pause: it sits before Desktop. |

What the record covers:

- **720 px, two long names (100% text).** Both tabs fit, both are drawn whole. At 720 px RichFiles lays
  its content out wider than 483 px, so the review's two-tab overflow does not happen there at 100% text.
- **720 px and 1000 px, three long names at 150% text (360 px tabs).** The tabs overflow (a 209 px and a
  489 px viewport). With the first tab selected, the wheel notch by notch and the right count press by
  press bring every tab wholly into view, none cut. The left count and notches back bring the first back.
  A trackpad's precise deltas cannot be posted by the VM's pointer tool; `BrowserTabStripTests` covers the
  swipe.
- **The quick drag.** Pressed, moved 12, 56 and 94 px with 20 ms between, released at once 23.5 px past
  the 70.5 px crossing point: it landed in the crossed slot in both themes.
- Every earlier check of the walk (his 8 and 14 tabs at 1400 and 1000 px, the wheel, the counts, the
  two-place drag, the order after relaunch, a close button) passed again. RichFiles was quit by its own
  Apple Event after every part. The walk confirmed its process was gone at the end.
