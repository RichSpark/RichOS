# How RichDesktop works

RichDesktop is a macOS companion that arranges real application windows. An app still owns its documents, keyboard input and native windows. RichDesktop supplies a way to work below an app’s minimum size, gather windows into a temporary view and return to the previous arrangement.

**A thin edge at the side of the screen is intentional.** A compact icon represents a running window. RichDesktop moves the native window almost entirely outside the display and keeps it unminimized. The user moves and resizes the icon while the real window stays parked. An app that has been quit and launched again should open a usable window, even if it remembers the old parking position.

## Try the main workflow

1. Open RichDesktop from RichOS. The suite’s Open RichDesktop command opens **Overview**. Choose **Desktop** to work directly on the Mac desktop. Allow Accessibility control in the test guest. Use Settings to check the active bindings if a shortcut is unavailable.
2. With two ordinary windows open, press Control–Option–R, release the keys and drag a side of one window inward. A side changes one dimension. A corner changes both. Dragging inside uses the initial movement to select the axis. The opposite edge stays anchored.
3. Keep pulling past the app’s native minimum. An icon appears in place without a Dock minimize animation. Drag its center to move it, then drag its edge to resize it. It stays compact after release, even if enlarged. A single click selects it. Double-click, select and press Return or choose **Open Window** from the compact windows section of the menu to reopen it.
4. With an icon and a regular window on Desktop, press Control–Option–S and drag a rectangle across visible parts of both. Check the highlights before release. The sweep opens a working view with the real windows in the selected arrangement. Type in one. A window outside the sweep should stay out.
5. Step out to return to the prior arrangement. A borrowed compact window returns to its icon. Edits in the app survive. Escape during an armed gesture or drag cancels that operation. A plain click or the end of a drag must never substitute for an explicit open.

## Which object is on screen?

| State | What to check | Expected behavior |
| --- | --- | --- |
| Ordinary app window | App process and native window frame | Normal app input, movement and resizing continue. |
| Compact on Desktop | A RichDesktop tile and the original app window, with the same process, launch time and window number as before compaction | The tile is the user-facing window. The native window stays alive with AXMinimized false. Its outermost one-point strip and shadow are allowed. |
| Compact in a working view | A working tile and the current visit’s saved native origin | Working tiles are temporary. They can exist without a saved Desktop record. Membership changes must preserve retained tiles. |
| Compact window borrowed by a sweep | The Desktop identity is retained while the native window is in use | The icon can be hidden temporarily. Returning restores the Desktop arrangement. |
| Minimized by macOS | AXMinimized is true | Minimized Windows lists genuine minimized windows. Choosing one restores that window. Compact icons do not belong in this list. |
| Hidden, on another Space, full-screen, behind a sheet or unavailable | Inspect the app, Accessibility state and current Space | A missing on-screen row alone cannot establish that a window closed. Respect modal input and avoid speculative moves. |
| Closed or replaced | The prior process ended or the window identity changed | A stale tile cannot stand in for a new window. Saved views may retain a place needing reconnection. |

### Why one point remains visible

The native frame uses WindowServer coordinates, with the vertical axis increasing downward. [NativeFocus](Sources/RichDesktopApp/NativeFocus.swift) tries the outside left edge first, then the outside right. For a left edge at zero and a 648-point window, the requested x is −647. The rightmost point remains on the display. macOS may keep part of the title bar vertically in range. Check all displays when evaluating the result. A negative coordinate can also describe an ordinary window fully visible on a display to the left.

The compact icon’s position and the native parking position serve different purposes. Moving the icon changes its intended Desktop location. Moving the native window into reach on every activation would undo compaction. The shipped app deliberately avoids Screen Recording for this feature. The packaging check rejects screen capture imports. Do not hide the trace with a screenshot or change parking to macOS minimization.

During screen lock and unlock, WindowServer can report a scaled picture of the desktop. Even a parked window can briefly appear to extend well onto a display. Before dropping a live icon because its window appears to have reopened, RichDesktop checks the original Accessibility element off the main thread. The app and a fresh WindowServer reading must agree on the new frame for that same window. A missing or conflicting reading leaves the icon and its record intact.

## Quitting, reopening and restoring

| Action | Correct result | Regression to catch |
| --- | --- | --- |
| Activate an app that still owns a compact window | Keep the existing icon and parked window linked while the window stays parked. If the app itself restores the window into view, retire the redundant tile. | Automatic expansion merely because the window gains focus. |
| Quit RichDesktop while the other apps remain open | Return the native windows to usable positions and retain the Desktop arrangement for those same windows. | Leaving a live app inaccessible after its icon disappears. |
| Restart RichDesktop with those same windows | Revalidate each identity and observed frame. Reapply compaction to unchanged windows. After an update or a quiet suite start, show restored icons immediately without opening Overview or taking focus. With no restored icons the companion stays in the background. | Moving an independently changed window or treating a hidden tile as abandoned. |
| Quit the app that owns a compact window | Remove its tile when the app ends. Keep unrelated windows and icons in place. | A dead tile or a change to another app’s compact window. |
| Launch that app again from the Dock or Launchpad | A new process should present a usable native window. Leave a normal launch alone. If the app inherited a parking position, recover the window without creating a replacement icon. | Menu bar and Dock indicate the app is active, yet the new window stays parked and has no usable tile. |
| Disconnect, reconnect or wake a display | Recheck live display bounds, parking and the remembered home display. Preserve the user’s independent moves. | A window stranded on a removed display, an exposed parked window or a move of an unrelated window. |

Treat relaunches as separate attempts. Repeated Dock clicks can all be reopen requests to an app that started before the recording. A Dock dot, the active menu bar and an app reporting visible windows do not establish a usable window. Record the old and new process identifiers, launch times, window numbers, tile frames, native frames and minimized flags. The title and bundle name alone cannot identify a window. A usable sibling can appear before the intended window. A single successful attempt cannot rule out an intermittent failure.

### Diagnose a window that looks missing

1. Establish the recording’s start time, time zone and build. Add the elapsed time of the reported action. Check for an earlier launch, an update, a display change or a companion restart. A screen recording can start after the failure began.
2. Read the relevant interval of `~/Library/Logs/RichOS/richdesktop-timing.jsonl`. Compare `atMS` (Unix milliseconds) and `build`. In RichDoctor look under Configuration for the RichDesktop timing log. The collector selects a time window and accepts known fields. An absent sample cannot prove that an operation succeeded, failed or never ran.
3. Check macOS unified logs within that interval, including the minutes preceding it. Filter to the relevant process and AppKit’s StateRestoration category. Compare process identifiers and launch times. Where available, check reopen callbacks and the app’s own visible-window flag. That flag can be true for a one-point intersection. Look for multiple restored windows and their order. Avoid exporting arbitrary logs or document details.
4. Check the modification time of `Compact Windows.json` before interpreting its current contents. A file changed after the incident cannot establish the earlier state. A saved Desktop record, a working tile, an unrepresented native window and an app’s own restored state are distinct. Compare the timeline with the previous fix and its failing baseline.
5. Reproduce the state in a disposable guest. Capture the native frame, AXMinimized, tile and current view as well as process identity. Identify what was injected and what happened naturally. Verify each unaffected window. If a launch restored ordinary geometry, that run never exercised recovery.

### When recovery may move a window

RichDesktop checks the foreground app on Desktop, including after a quiet suite start. It waits out resizing, restoration, display repair and other active gestures. A live Desktop or working tile owns its native window. A window parked during a resize is protected before the icon exists.

- **Exact history.** A unique match to a parked frame from an earlier launch of the same bundle uses the saved icon position on its home display. A reachable sibling can arrive first. Keep the record during startup and consume it after confirmed placement.
- **New process without a unique match.** Watch the first foreground visit. An eligible, focused window first presented at a valid parking origin can recover into the usable area. A sibling presented earlier does not disqualify it. A window already seen in reach during that visit is excluded from this fallback.
- **Already running.** At foreground entry, if no title is in reach, consider only windows present at that observation. A usable sibling rules out this fallback. The focused native window must have a unique Accessibility match, no live icon and exactly the one-point intersection at a valid outside corner, allowing the system’s vertical title adjustment. A wider overhang, duplicate frame or ordinary negative coordinate is insufficient.
- **After matching.** Recheck the process, display set, input and tile ownership before placement. Confirm the resulting frame. Never infer success from a successful Accessibility call alone.

For these decisions `desktopReopen` includes `compactReason`, shown as `compact_reason` by RichDoctor. Other operations can also use `desktopReopen` without that field. `exactRecord`, `missingRecord`, `changedRecord` and `runningWindow` identify the placement path. Check the outcome and confirmed count. `waitingForSibling`, `liveTile`, `noCandidate`, `noEligibleMatch` and `stateChanged` explain a deferred or skipped attempt. When an app appears to reopen a compact window, `unconfirmedFrame` means the icon was retained and `appReopened` means the move was verified. The log omits window titles, app names and native coordinates. Repeated identical skips are coalesced.

## Views and window management

- **Desktop** is the ordinary Mac desktop. **Overview** is a spatial canvas. **Workspace Map** navigates workspaces. **Saved Views** finds named views. Back and Forward follow history. Step Out and Step In change depth. A free-spinning wheel’s momentum should not take several steps for one deliberate roll.
- **New Workspace** lets you choose existing windows. Arrange changes the canvas, including groups and positions. Removing a member leaves the source app open. A new window requires a deliberate choice to include it. Check the member list for windows that need attention, are covered or have only a preview.
- **Save This View** records a named view. A temporary working change leaves the saved layout intact until **Update Saved View**. Use **Save as New** for a separate copy. A saved place cannot recreate unsaved app content. Confirm the actual source when reconnecting missing or ambiguous members.
- **Snapping** aligns edges. A new magnetic target is within 10 points and an active target holds through 14 points. A connected resize line can be grabbed across a gap of up to 8 points. Compact icons have a 96 × 96 point floor. Keep the threshold for pulling past a native minimum separate from the icon floor. See [WindowEdges](Sources/RichDesktopApp/WindowEdges.swift).
- **Docking** links windows into an arrangement. Drag by a title bar to an offered target or use **Dock…**. Check the preview before releasing. Dragging over the body of a window alone should leave it independent. Shared lines resize members together. Fill and Back to Size change the arrangement’s presentation. Layout Undo belongs to RichDesktop. Command–Z in an app still edits that app’s document.
- **Controls** adapt to Dock size, orientation and available room. Use the menu bar if a panel is tucked away. The build entry there shows the version. Settings include window docking, wheel direction and sensitivity, panel appearance, shortcuts and startup behavior. Stage Manager limits direct manipulation. Check permissions, active view, current drag and pending dialogs before diagnosing ignored input.

### Timing a Desktop sweep

A sweep of compact windows on one display used to reopen each at its old size before resizing the whole set. RichDesktop now verifies the parked windows and moves them directly into the working layout when the entire selection qualifies. An app can change its height or shift along its parked edge. A sweep uses its current frame only after checking the same native window is still parked at the same one-point edge. When every native window on the display matches a selected icon, the sweep can reuse those elements in the current stacking order. The placement worker still verifies each app and frame before writing. An extra or changed window requires ordinary discovery. It keeps the original frames for repair and Step Out. Mixed selections and cross-display restores still use the regular opening path.

During the last part of a multi-window zoom the edges of the tiles keep expanding as the real documents show through. RichDesktop draws only a tint and the edges. The temporary panel ignores clicks and cannot take keyboard focus. There are no screenshots or copies of app content. Window placement, keyboard transfer and ordering follow the same checks with or without the effect.

Partial sweeps, overlapping or substantially different window frames, Reduce Motion and Reduce Transparency use the direct reveal. If the native handoff outlasts the short animation, the windows appear as soon as the handoff is ready. Neither path waits for the effect.

When an app enforces a minimum size, the final split can differ from the projected split. Previously the canvas could spend another 440 ms animating that correction before handing over the windows. A direct Desktop sweep now approaches the projected bounds while the apps resize. Once placement is verified, the canvas finishes moving during keyboard and stacking work. No animation timer holds back the real windows. Reduce Motion skips the zoom. A slow app can still delay placement.

In RichDoctor’s RichDesktop timing log, match the operation ID across these stages. For a direct sweep, each duration starts at release.

- `sweepTransition` records the first canvas paint.
- `sweepFromParking` marks a verified selection going directly from parking into placement. Other paths omit this stage.
- `sweepPlacement` records the verified native frame count.
- `sweepReveal` records whether the moving edges were presented. An unavailable effect falls back to the direct reveal. This event does not measure native content visibility.
- `desktopHandoff` records the result of checking the window order and keyboard destination. Use the full duration for release to handoff. Subtract the placement duration only to isolate the work after placement. Check that both stages completed with all selected windows confirmed.

For the three-icon regression, run the signed guest command below with `--compact-sweep` in place of `--compact-recovery`. The 1920 × 1080 scenario sweeps Mail, Calendar and Notes, checks that handoff completes within 50 ms of placement and checks Step Out. Use a guest recording to verify visible timing separately. Check that the documents show through the expanding edges, click into a different app during the reveal and verify the panel disappears. Compare the last resize with the first frame showing all three apps. At 60 fps, 50 ms is three frame intervals. The timing log cannot tell when pixels reached the display.

## Default shortcuts

| Keys | Action |
| --- | --- |
| Control–Option–Space / Control–Option–D | Overview / Desktop |
| Control–Option–R / Control–Option–S | Resize / Sweep |
| Control–Option–↑ / Control–Option–↓ | Step Out / Step In |
| Control–Option–[ / Control–Option–] | Back / Forward |
| Control–Option–K / Control–Option–F | Dock / Fill or Back to Size |
| Control–Option–Z / Control–Option–M | Undo layout change / Minimized Windows |
| Option–Command–S / Option–Space | Save This View / Saved Views |
| Escape on the canvas | Step out one level |

These are defaults. Check [DesktopShortcuts](Sources/RichDesktopApp/DesktopShortcuts.swift) for remapping, conflicts and VoiceOver reservations. The suite’s Find a Project binding is local to RichOS.

## Code and storage map

Start with the row that matches the action. All three JSON files live under the user’s Library/Application Support/RichDesktop folder. They can contain private information. Inspect only what the diagnosis needs in a disposable guest.

| Question | Where to look |
| --- | --- |
| How does the suite open the companion? | [Suite bridge](../../app/src-tauri/src/richdesktop.rs), [suite settings page](../../app/ui/richdesktop-page.js), [DesktopLogin](Sources/RichDesktopApp/DesktopLogin.swift) and [DesktopPreferences](Sources/RichDesktopApp/DesktopPreferences.swift). The quiet launch and the Overview URL have different effects. |
| Which window does a gesture affect? | [DesktopGestures](Sources/RichDesktopApp/DesktopGestures.swift) handles input, tile membership and the Desktop records in `Compact Windows.json`. [WindowEdges](Sources/RichDesktopApp/WindowEdges.swift) calculates resize and snap geometry. |
| What changed between launches? | In [RichDesktop.swift](Sources/RichDesktopApp/RichDesktop.swift) follow `compactDesktopWindow`, `parkCompactWindow`, `openTilesForQuit`, `resumeCompactWindows` and `recoverRelaunchedCompactWindow`. Compare `original` (native frame), `frame` (icon), `home` (display), `parkingX` (requested position) and `observed` (actual readback). A clean quit can update the readback to a normal frame. |
| Can a native move be trusted? | [NativeWindows](Sources/RichDesktopApp/NativeWindows.swift) compares WindowServer and Accessibility. [DockPlacement](Sources/RichDesktopApp/DockPlacement.swift) checks identity, eligibility and frame before writing and verifies the result. Never resolve a tie by title or apply a stale frame after independent movement. |
| Where are links and saved views? | [DockDrag](Sources/RichDesktopApp/DockDrag.swift) and [RestingDesktop](Sources/RichDesktopCore/RestingDesktop.swift) use `Resting.json` for live Desktop links. [LayoutStore](Sources/RichDesktopCore/LayoutStore.swift) handles `Workspaces.json`. Follow [workspace recovery](../../../docs/development/richdesktop-workspace-recovery.md) for library problems. Deleting state destroys evidence. |
| How can support distinguish outcomes? | [DesktopTiming](Sources/RichDesktopApp/DesktopTiming.swift) writes bounded counts, durations and outcomes to `~/Library/Logs/RichOS/richdesktop-timing.jsonl`. [RichDoctor](../../app/crates/richdoctor-core/src/collect.rs) collects the RichDesktop timing log. Correlate the build and time with guest observations. A timing sample alone cannot prove a usable result. |

## Regression checks before handoff

Read [verification and retries](../../../docs/development/verification-retries.md). [The RichDesktop suite](../../app/scripts/richdesktop.test.sh) runs the Swift tests and checks the signed package without launching the app. Use [the test VM](../../../docs/testvm.md) for window behavior. The [workspace walk](../../app/scripts/testvm/richdesktop-walk.py) covers canvas and working-view flows. For Mail use the guest’s [local test account](../../app/scripts/testvm/mail-account.sh).

The default workspace walk ends with a quiet-start regression using a running Mail viewer. To isolate it, run the following from the repository root with an existing signed app, an empty guest home and a fresh evidence directory. The guest supplies the account and all GUI input.

```sh
vm="$PWD/richos/app/scripts/testvm"
TESTVM_DISPLAY=1920x1080 python3 "$vm/run-walk.py" --no-app --engine "" \
  --home "$empty_home" --report "$evidence/report.json" -- \
  "$vm/richdesktop-walk.py" --compact-recovery "$signed_app" --out "$evidence/frames"
```

The walk sets the window to a parking origin before RichDesktop starts, activates it through the Dock and checks the same process, size, visibility and diagnostic outcome. [CompactRecoveryTests](Tests/RichDesktopAppTests/CompactRecoveryTests.swift) covers process reuse, delayed siblings, live icons, ambiguous matches and multi-display geometry in the Swift suite.

For compact-window work, collect frames and identities before compaction, after moving the tile, after each exit and after each relaunch. Use a real app. Keep a second compact app as a control.

1. Verify the icon can be moved, resized and selected while its unminimized window remains parked. Explicitly open it and confirm the same native window returns. Repeat with a sweep and Step Out.
2. Restart RichDesktop while both apps stay alive. Verify both exact tile frames on returning to Desktop. Check a quiet launch separately.
3. Quit one compact app through its Dock menu. Confirm the process exited and its icon disappeared. Relaunch through the Dock and repeat through Launchpad. Require a new process, a reachable title on an attached display, working input and no replacement tile. Check the untouched peer’s native and icon frames.
4. Cover a normal relaunch, inherited parking with an exact record, missing or changed history, a reachable sibling arriving first and duplicate frames. Where macOS restores a normal frame, report that result separately. Recreate the parked case deterministically in an isolated fixture and label any injected state.
5. Check a display with a negative origin and a changed usable area. Record which cases ran in a model and which ran in a guest. Preserve a failing baseline and the same checks against the candidate. Never drive the host desktop.

To check automatic restart, run the same signed guest with `--compact-update`. It starts the replacement helper after the old companion exits, verifies the actual icon windows and Finder focus before sending any RichDesktop command, then sweeps and steps out. This exercises the helper with an unchanged signed bundle. In RichDoctor, `updateRestart` reports the helper launch. The following `desktopReopen` with reason `liveTile` counts visible panels out of the compact windows restored on quiet start.

To test lock and unlock, run the signed three-window guest fixture with `--compact-lock` in place of `--compact-sweep` at 1920 × 1080. It checks the saved identities and icon frames during lock and after unlock, then performs the sweep and Step Out. Finally it moves just Mail back on screen to check that a genuine move retires only its icon.
