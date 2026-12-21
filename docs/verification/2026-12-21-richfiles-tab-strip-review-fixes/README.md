# RichFiles tab strip: the review fixes on the real app

The handover review `rv-20261221T154553Z-fdf65a11-4635` found a hidden tab that no wheel, swipe or count could
bring into a narrow window. It also found a quick drag that dropped back into its old slot. The mid-job review
`rv-20261221T165329Z-d33e3c50-ca44` found + past the window's edge with three long tabs at 720 px. It also found
the selected tab scrolled out of sight at 150% text. This walk ran on the signed standalone build of app code
`7922a7562` in the test VM, muted, on fixture folders, light (Daybreak) and dark (Sovereign). `checks.txt` is
its record: 135 checks, 0 failed.

| Picture | What it shows |
|---|---|
| 01 / 04 | The 720 px window, three long names at 100% text, the first selected, after one wheel notch: the selected tab held at the left end with its close button, the third tab whole beside it, + and Workspaces inside the window. |
| 02 / 05 | The 720 px window at 150% text, four long names, after two notches: the selected tab held, another tab whole beside it. At this size each tab is about 86 px wide, so the names are cut to a letter or two. |
| 03 / 06 | After "2026-12-12_2" was dragged one place left and let go the moment it passed Desktop's middle, with no pause: it sits before Desktop. |

What the record covers:

- **720 px, two long names (100% text).** Both tabs are drawn whole, cut short to fit, with no counts.
- **720 px with three long names at 100% text; four at 150% text at 720 and 1000 px.** The tabs scroll. With
  the first tab selected, the wheel notch by notch and the right count press by press bring every tab wholly
  into view, none cut. In every one of those states the selected tab is drawn whole and + is inside the
  window. A trackpad's precise deltas cannot be posted by the VM's pointer tool; `BrowserTabStripTests`
  covers the swipe.
- **The quick drag.** Pressed, moved 12, 56 and 94 px with 20 ms between, released at once 23.5 px past
  the 70.5 px crossing point: it landed in the crossed slot in both themes.
- Every earlier check of the walk passed again: his 8 and 14 tabs at 1400 and 1000 px, the wheel, the
  counts, the two-place drag, the order after relaunch and a close button. RichFiles was quit by its own
  Apple Event after every part. The walk confirmed its process was gone at the end.
