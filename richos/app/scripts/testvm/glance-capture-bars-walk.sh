#!/bin/bash
# RichGlance's two capture bars (round 119) on the real app in a disposable, muted macOS guest, light
# and dark: the capture bar while aiming and the after-capture bar once a region, window or display is
# chosen, each state screenshotted, every key a badge names pressed (Space, Shift-Space, T, P, esc,
# Return, C, E, Cmd-S, S) and what it did read from RichGlance's accessibility tree or the guest. After
# each of C, E, Cmd-S, P and S the gold sits on that key's button and Return runs it; the magnifier and
# the size beside it are never under the after-capture bar.
#
#   glance-capture-bars-walk.sh <RichFiles.app> <out-dir> [light dark]
#   TESTVM_DISPLAY=1440x900 glance-capture-bars-walk.sh ...    round 119's own size, for the side-by-sides
#   glance-capture-bars-beside.py <out-dir> <round-119>/captures <dir>    then each state beside round 119's
#   TESTVM_DISPLAY=1024x768 glance-capture-bars-walk.sh ...    the same on a display narrower than the bars
#
# Uses glance-scroll-walk.sh's fixture app as the window being captured and as the guest's input
# probe; keys are pressed at the HID event tap with hid-key.py. Every screenshot is
# <out-dir>/<theme>-<step>.png and every check is one PASS or FAIL line in <out-dir>/walk.log. It quits
# RichGlance and the fixture by process ID and confirms both are gone; stop.sh removes the guest.
set -euo pipefail
T="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" != --guest ]; then
    APP="${1:?usage: glance-capture-bars-walk.sh <RichFiles.app> <out-dir> [light dark]}"
    OUT="${2:?usage: glance-capture-bars-walk.sh <RichFiles.app> <out-dir> [light dark]}"
    shift 2
    THEMES="${*:-light dark}"
    [ "$(basename "$APP")" = RichFiles.app ] && [ -d "$APP" ] || { echo "not a RichFiles.app: $APP" >&2; exit 2; }
    mkdir -p "$OUT"
    OUT="$(cd "$OUT" && pwd)"
    WORK="$(mktemp -d "${TMPDIR:?}/glance-bars-walk.XXXXXX")"
    trap 'rm -rf -- "$WORK"' EXIT
    fixture="$WORK/Scroll Fixture.app"
    mkdir -p "$fixture/Contents/MacOS"
    cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>app.richos.test.capturepattern</string>
	<key>CFBundleExecutable</key><string>CaptureProbe</string>
	<key>CFBundleName</key><string>Scroll Fixture</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
    xcrun swiftc -O -target arm64-apple-macosx13.0 -o "$fixture/Contents/MacOS/CaptureProbe" "$T/glance-scroll-fixture.swift"
    codesign --force --sign - "$fixture"
    ditto -c -k --keepParent "$fixture" "$WORK/fixture.zip"
    ditto -c -k --keepParent "$APP" "$WORK/app.zip"
    python3 "$T/slots.py" run --wait "${GLANCE_WALK_WAIT:-1800}" --purpose "RichGlance capture bars walk" -- \
        bash "$0" --guest "$WORK" "$OUT" "$THEMES" 2>&1 | tee "$OUT/walk.log"
    exit "${PIPESTATUS[0]}"
fi

# The guest part, inside a held slot.
work="$2"
evidence="$3"
themes="$4"
# shellcheck source=lib.sh
. "$T/lib.sh"
preflight_tart
vm="glance-bars-$(/usr/bin/uuidgen | cut -c1-8 | tr '[:upper:]' '[:lower:]')"
state="$TESTVM_RUN/$vm"
slot=$(python3 "$T/slots.py" check)
mkdir -p "$state"
printf '%s\n' "$slot" > "$state/slot"
trap '"$T/stop.sh" "$vm"' EXIT
vm_exists "$TESTVM_BASE_VM"
if vm_running "$TESTVM_BASE_VM"; then die 'test base is already running'; fi
tart clone "$TESTVM_BASE_VM" "$vm"
printf 'ephemeral\n' > "$state/ephemeral"
tart set "$vm" --cpu "$TESTVM_CPU" --memory "$TESTVM_RAM_MB" --display "$TESTVM_DISPLAY"
nohup "$TART_BIN" run "$vm" --no-graphics --no-clipboard --no-audio > "$TESTVM_LOG/$vm.log" 2>&1 &
printf '%s\n' "$!" > "$state/vm.pid"
printf 'off\n' > "$state/audio"
vm_ip "$vm" > "$state/ip"
for i in $(seq 1 30); do
    if guest_ssh "$vm" /usr/bin/true 2>/dev/null; then break; fi
    test "$i" -lt 30
    sleep 2
done
stage_walk_inputs "$vm" "$(cat "$state/ip")" "$T" || die "could not stage the guest's walk input tools"
guest() { "$T/guest.sh" "$vm" "$@"; }
display_w="${TESTVM_DISPLAY%x*}"
display_h="${TESTVM_DISPLAY#*x}"
display_px="$display_w × $display_h px"
probe() {
    local fixture="/Users/$TESTVM_GUEST_USER/Applications/Scroll Fixture.app/Contents/MacOS/CaptureProbe" command
    case "$1" in
        down|drag|press|glance-press|approve-capture-reminder|scroll)
            printf -v command '%q ' "$fixture" "$@"
            guest "/usr/bin/python3 -B \"\$HOME/testvm/.walk-tools/walk_banners.py\" >/dev/null && exec $command"
            ;;
        *) guest "$fixture" "$@" ;;
    esac
}
theme=light
# Each screenshot also records where the bar on screen is (for the side-by-side crops).
shot() {
    "$T/shot.sh" "$vm" "$evidence/$theme-$1.png" >/dev/null
    local bar
    bar=$(probe glance-frame 'Capture actions' 2>/dev/null || probe glance-frame Capture 2>/dev/null || true)
    printf 'shot %s-%s.png bar %s\n' "$theme" "$1" "${bar:-none}"
}
# One key at the HID tap, with the character the keyboard gives it.
key() { guest "/usr/bin/python3 -B \"\$HOME/hid-key.py\" $*" >/dev/null; sleep 0.6; }
fails=0
check() {
    local name="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then printf 'PASS %s: %s\n' "$name" "$actual"
    else printf 'FAIL %s: %s (expected %s)\n' "$name" "$actual" "$expected"; fails=$((fails+1)); fi
}
wait_for() {
    local expected="$1" actual; shift
    for _ in $(seq 1 40); do
        actual=$(probe "$@" 2>/dev/null || true)
        if [ "$actual" = "$expected" ]; then return 0; fi
        probe approve-capture-reminder >/dev/null 2>&1 || true
        sleep 0.25
    done
    printf 'FAIL waiting for %s = %s (last %s)\n' "$*" "$expected" "$actual"
    shot "failed-$(date +%s)" || true
    return 1
}
guest /usr/bin/sw_vers -productVersion
guest --push "$work/fixture.zip" /Users/admin/fixture.zip
guest --push "$work/app.zip" /Users/admin/walk-app.zip
guest --push "$T/hid-key.py" /Users/admin/hid-key.py
guest 'mkdir -p ~/Applications; ditto -x -k ~/fixture.zip ~/Applications; ditto -x -k ~/walk-app.zip ~/Applications'
viewer=/Users/admin/Applications/RichFiles.app/Contents/Applications/RichGlance.app
guest codesign --verify --deep --strict "$viewer"
printf 'PASS signed: codesign --verify --deep --strict %s\n' "$viewer"
guest_ssh "$vm" /usr/bin/python3 - < "$T/capture-consent.py"
# Disposable guest only: the screen capture grant RichGlance needs (as glance-scroll-walk.sh).
for guest_app in "$viewer" "${viewer%/Contents/Applications/*}"; do
    guest /bin/bash -s -- "$guest_app" <<'GRANT'
set -euo pipefail
app="$1"
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
requirement=$(/usr/bin/codesign -d -r- "$app" 2>&1 | sed -n 's/^#* *designated => //p')
record=$(mktemp -d)
trap 'rm -rf "$record"' EXIT
/usr/bin/csreq -r "=$requirement" -b "$record/requirement"
blob=$(xxd -p "$record/requirement" | tr -d '\n')
sql="INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier_type,indirect_object_identifier,flags,last_modified) VALUES ('kTCCServiceScreenCapture','$id',0,2,3,1,X'$blob',0,'UNUSED',0,strftime('%s','now'));"
sudo -n /usr/bin/sqlite3 -cmd ".timeout 5000" '/Library/Application Support/com.apple.TCC/TCC.db' "$sql"
GRANT
done
guest 'sudo -n /usr/bin/killall tccd || true'

quit_glance() {
    local pid
    pid=$(probe app-pid app.richos.richglance || true)
    if [ -n "$pid" ] && [ "$pid" != 0 ]; then guest kill "$pid" || true; fi
    wait_for 0 app-pid app.richos.richglance
}

# Opens the overlay over the fixture window, as the global shortcut does, and waits for it.
start_capture() {
    local origin id
    guest open -a "/Users/admin/Applications/Scroll Fixture.app" --args page grid
    wait_for app.richos.test.capturepattern front
    origin=$(probe app-pid app.richos.test.capturepattern)
    probe move 840 700
    id=$(uuidgen | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2016  # $HOME, $1 and $2 are the guest shell's, expanded there
    guest /bin/bash -c 'dir="$HOME/Library/Application Support/app.richos.richglance/Capture Requests"; umask 077; mkdir -p "$dir"; printf "%s" "$2" > "$dir/$1"' bash "$id" "$origin"
    guest open -g -a "$viewer" "richglance-capture://request/$id" --args --capture-request
    # macOS can put its capture reminder over the overlay; acknowledge it (disposable guest only)
    # and go on only once the overlay has held the key window for five readings in a row.
    local stable=0 front
    for _ in $(seq 1 60); do
        front="$(probe front || true)"
        if [ "$(probe approve-capture-reminder 2>/dev/null || true)" = yes ]; then
            stable=0
        elif [ "$front" = com.apple.UserNotificationCenter ]; then
            probe press Allow || true
            stable=0
        elif [ "$(probe selection 2>/dev/null || true)" = "Display $display_px" ]; then
            stable=$((stable+1))
            if [ "$stable" -eq 5 ]; then break; fi
        else
            stable=0
        fi
        sleep 0.3
    done
    if [ "$stable" -ne 5 ]; then shot failed-start || true; return 1; fi
    sleep 0.5
}

# A region over the fixture's grid; the action bar opens below it.
select_region() {
    for _ in 1 2 3; do
        if ! "$T/pointer-drag.sh" "$vm" 200,162 776,524 --step 45 --pause 0.02 --rest 0.1 --app RichGlance; then
            probe drag 200 162 776 524
        fi
        if [ "$(probe selection 2>/dev/null || true)" = 'Crop 576 × 362 px' ]; then break; fi
    done
    wait_for 'Crop 576 × 362 px' selection
    sleep 0.4
}

sentence() { probe glance-value 'Capture actions' 2>/dev/null || true; }
size='576 × 362 px'
back_to='Scroll Fixture'
# A bar is whole on the display, 8 pt in from each side (it is scaled down on a narrower display).
on_display() {
    local x y w h
    read -r x y w h <<< "$(probe glance-frame "$1" 2>/dev/null || echo '-1 0 0 0')"
    if [ "$x" -ge 7 ] && [ $((x + w)) -le $((display_w - 7)) ] && [ $((y + h)) -le "$display_h" ]; then echo whole; else echo "cut: $x $y $w $h"; fi
}
# Whether the after-capture bar covers a piece drawn on the overlay ("Magnifier", "Selection size").
uncovered() {
    local ax ay aw ah bx by bw bh w h
    read -r ax ay aw ah <<< "$(probe glance-frame 'Capture actions' 2>/dev/null || echo '- - - -')"
    read -r bx by bw bh <<< "$(probe glance-frame "$1" 2>/dev/null || echo '- - - -')"
    if [ "$ax" = - ] || [ "$bx" = - ]; then echo "not found: bar $ax, $1 $bx"; return; fi
    w=$(( (ax + aw < bx + bw ? ax + aw : bx + bw) - (ax > bx ? ax : bx) ))
    h=$(( (ay + ah < by + bh ? ay + ah : by + bh) - (ay > by ? ay : by) ))
    if [ "$w" -gt 0 ] && [ "$h" -gt 0 ]; then echo "covered ${w} x ${h} pt (bar $ax $ay $aw $ah, $1 $bx $by $bw $bh)"
    else printf 'frames: bar %s %s %s %s, %s %s %s %s %s
' "$ax" "$ay" "$aw" "$ah" "$1" "$bx" "$by" "$bw" "$bh" >&2; echo clear; fi
}

for theme in $themes; do
    if [ "$theme" = dark ]; then guest defaults write -g AppleInterfaceStyle -string Dark
    else guest 'defaults delete -g AppleInterfaceStyle 2>/dev/null || true'; fi
    guest 'osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to '"$([ "$theme" = dark ] && echo true || echo false)"'" 2>/dev/null || true'
    printf '== %s ==\n' "$theme"

    # The capture bar while aiming: Space, T, P, then Esc leaves.
    start_capture
    shot 01-aiming
    check "aiming: the capture bar is whole on the display" whole "$(on_display Capture)"
    key 49 --char 20; check "aiming, Space: Window chosen" 1 "$(probe glance-value Window)"; shot 05-window-aiming
    key 49 --char 20; check "aiming, Space: Display chosen" 1 "$(probe glance-value Display)"; shot 07-display-aiming
    key 49 --char 20; check "aiming, Space: Region chosen" 1 "$(probe glance-value Region)"
    key 17 --char 74; check "aiming, T: delay 3 s chosen" 1 "$(probe glance-value '3 s')"; shot 01b-aiming-t-3s
    key 17 --char 74; key 17 --char 74; key 17 --char 74; check "aiming, T three more times: None" 1 "$(probe glance-value None)"
    key 35 --char 70; check "aiming, P: pointer on" 1 "$(probe glance-value Pointer)"; shot 01c-aiming-p-on
    key 35 --char 70; check "aiming, P: pointer off" 0 "$(probe glance-value Pointer)"
    key 53 --char 1b; sleep 0.6; check "aiming, esc (Cancel): back in the app it started from" app.richos.test.capturepattern "$(probe front)"
    quit_glance

    # A region: the capture bar leaves, the after-capture bar walks with Space.
    start_capture; select_region
    shot 03-selection-made
    check "region: the capture bar left" absent "$(probe glance-observe-window Region 2>/dev/null || echo unobserved)"
    check "region: the sentence" "Return copies $size and takes you back to $back_to." "$(sentence)"
    check "region: the after-capture bar is whole on the display" whole "$(on_display 'Capture actions')"
    key 49 --char 20; shot 04-space-pressed; check "Space: Open in Editor is gold" "Return opens $size in the editor." "$(sentence)"
    key 49 --char 20; shot 21-gold-save; check "Space: Save PNG… is gold" "Return saves $size as a PNG file." "$(sentence)"
    key 49 --char 20; shot 22-gold-pin; check "Space: Pin to Screen is gold" "Return pins $size to the screen, right where it is." "$(sentence)"
    key 49 --char 20; shot 23-gold-scroll; check "Space: Scrolling Capture… is gold" "Return shows the four ways to scroll this area." "$(sentence)"
    key 49 --char 20; check "Space: around to Copy Image" "Return copies $size and takes you back to $back_to." "$(sentence)"
    key 49 --char 20 --shift; check "Shift-Space: back to Scrolling Capture…" "Return shows the four ways to scroll this area." "$(sentence)"
    key 49 --char 20
    key 17 --char 74; shot 09-delay-set; check "T on the selection: 3 s" "Return copies $size after 3 s and takes you back to $back_to." "$(sentence)"
    key 17 --char 74; key 17 --char 74; key 17 --char 74
    probe glance-press Pointer; sleep 0.8; check "Pointer setting: on" 1 "$(probe glance-value Pointer)"; shot 09b-pointer-on
    probe glance-press Pointer; sleep 0.8; check "Pointer setting: off" 0 "$(probe glance-value Pointer)"
    key 1 --char 73; sleep 0.8; shot 28-scrolling-menu; check "S: the four ways to scroll" yes "$(probe glance-has 'Auto Scroll Down and Right')"
    key 53 --char 1b; sleep 0.4
    check "after S: Scrolling Capture… is gold" "Return shows the four ways to scroll this area." "$(sentence)"
    key 36 --char 0d; sleep 0.8; check "Return after S: the four ways again" yes "$(probe glance-has 'Auto Scroll Down and Right')"
    key 53 --char 1b; sleep 0.4
    probe glance-press 'Starts on'; sleep 0.8; shot 25-starts-on-menu
    check "Starts on: its menu" yes "$(probe glance-has 'Return starts on Open in Editor')"
    key 53 --char 1b; sleep 0.4
    key 53 --char 1b; sleep 0.6; shot 12-back-aiming
    check "esc (Back): aiming again, the capture bar is back" 1 "$(probe glance-value Region)"
    key 53 --char 1b
    quit_glance

    # Resizing keeps the button Space chose: Save PNG… gold, then the bottom right corner dragged
    # across the left edge (the box is empty for a moment) and Space pressed during the drag.
    start_capture; select_region
    key 49 --char 20; key 49 --char 20
    "$T/pointer-drag.sh" "$vm" 776,524 150,500 --step 45 --pause 0.02 --rest 0.1 --app RichGlance >/dev/null
    sleep 0.6; shot 13-resized-save-still-gold
    check "resize across the edge: Save PNG… is still gold" "Return saves" "$(sentence | cut -c1-12)"
    key 53 --char 1b; key 53 --char 1b
    quit_glance

    # A large selection: the lens keeps clear of the after-capture bar.
    start_capture
    "$T/pointer-drag.sh" "$vm" 100,100 $((display_w - 180)),$((display_h - 250)) --step 45 --pause 0.02 --rest 0.1 --app RichGlance >/dev/null
    sleep 0.6; shot 31-large-selection-lens-clear
    check "large selection: the bar does not cover the magnifier" clear "$(uncovered Magnifier)"
    check "large selection: the bar does not cover the size" clear "$(uncovered 'Selection size')"
    key 53 --char 1b; key 53 --char 1b
    quit_glance

    # The review's drag (rv-20261130T165301Z-7adc3a6b-e791#3): (420, 740) to (850, 830) on a
    # 1440 × 900 display, scaled to this one. Every quadrant beside the pointer meets the bar above
    # the selection, so the lens slides past the bar.
    start_capture
    "$T/pointer-drag.sh" "$vm" $((420 * display_w / 1440)),$((740 * display_h / 900)) $((850 * display_w / 1440)),$((830 * display_h / 900)) --step 45 --pause 0.02 --rest 0.1 --app RichGlance >/dev/null
    sleep 0.6; shot 32-low-selection-lens-clear
    check "low selection: the after-capture bar is up" yes "$(probe glance-has 'Pin to Screen')"
    check "low selection: the bar does not cover the magnifier" clear "$(uncovered Magnifier)"
    check "low selection: the bar does not cover the size" clear "$(uncovered 'Selection size')"
    key 53 --char 1b; key 53 --char 1b
    quit_glance

    # A window and a display, chosen with Return.
    start_capture
    key 49 --char 20; probe move 480 340; sleep 0.6
    key 36 --char 0d; sleep 0.6; shot 06-window-chosen
    check "window chosen: the capture bar left" absent "$(probe glance-observe-window Window 2>/dev/null || echo unobserved)"
    check "window chosen: the after-capture bar" yes "$(probe glance-has 'Pin to Screen')"
    key 53 --char 1b; key 53 --char 1b
    quit_glance
    start_capture
    key 49 --char 20; key 49 --char 20
    key 36 --char 0d; sleep 0.6; shot 08-display-chosen
    check "display chosen: the after-capture bar" yes "$(probe glance-has 'Pin to Screen')"
    key 53 --char 1b; key 53 --char 1b
    quit_glance

    # The countdown: T to 10 s (long enough for a screenshot), then Return; Esc returns to the
    # selection with the same button gold.
    start_capture; select_region
    key 49 --char 20; key 17 --char 74; key 17 --char 74; key 17 --char 74
    key 36 --char 0d; sleep 0.8
    check "Return with a delay: the countdown, neither bar" '' "$(sentence)"
    shot 10-countdown
    key 53 --char 1b; sleep 0.8
    check "esc from the countdown: the same button gold" "Return opens $size in the editor after 10 s." "$(sentence)"
    key 17 --char 74
    key 53 --char 1b; key 53 --char 1b
    quit_glance

    # The keys that act, each on a fresh selection.
    start_capture; select_region
    guest 'osascript -e "set the clipboard to \"\""' || true
    key 36 --char 0d; check "Return (Copy Image gold): copied" "$size" "$(probe clipboard-size)"
    quit_glance
    start_capture; select_region
    guest 'osascript -e "set the clipboard to \"\""' || true
    key 8 --char 63; check "C: Copy Image" "$size" "$(probe clipboard-size)"
    quit_glance
    start_capture; select_region
    key 14 --char 65; sleep 1.5; shot 29-e-editor
    check "E: Open in Editor" yes "$(probe glance-has 'Copy Image')"
    quit_glance
    start_capture; select_region
    key 1 --char 73 --cmd; sleep 1.2; shot 27-cmd-s-save-panel
    check "⌘S: the save panel" yes "$(probe glance-has Save)"
    key 53 --char 1b; sleep 0.6; check "esc from the save panel keeps the selection" "Crop $size" "$(probe selection)"
    check "after ⌘S: Save PNG… is gold" "Return saves $size as a PNG file." "$(sentence)"
    key 36 --char 0d; sleep 1.2; check "Return after ⌘S: the save panel again" yes "$(probe glance-has Save)"
    key 53 --char 1b; sleep 0.4
    quit_glance
    start_capture; select_region
    key 49 --char 20; key 49 --char 20
    key 36 --char 0d; sleep 1.2; check "Return with Save PNG… gold: the save panel" yes "$(probe glance-has Save)"
    key 53 --char 1b; sleep 0.4
    quit_glance
    start_capture; select_region
    key 35 --char 70; sleep 1.2; shot 30-p-pinned
    check "P: Pin to Screen" yes "$(probe glance-has 'Click Through')"
    quit_glance

    # C, E and P with a 10 s delay, so the overlay stays: Esc from the countdown shows which button is
    # gold. T then sets the delay back to None and Return runs that button. C starts from Open in Editor.
    start_capture; select_region
    key 49 --char 20; key 17 --char 74; key 17 --char 74; key 17 --char 74
    key 8 --char 63; sleep 0.8; check "C with a delay: the countdown" '' "$(sentence)"
    key 53 --char 1b; sleep 0.8; shot 33-after-c-gold
    check "after C: Copy Image is gold" "Return copies $size after 10 s and takes you back to $back_to." "$(sentence)"
    key 17 --char 74
    guest 'osascript -e "set the clipboard to \"\""' || true
    key 36 --char 0d; sleep 0.8; check "Return after C: copied" "$size" "$(probe clipboard-size)"
    quit_glance
    start_capture; select_region
    key 17 --char 74; key 17 --char 74; key 17 --char 74
    key 14 --char 65; sleep 0.8; check "E with a delay: the countdown" '' "$(sentence)"
    key 53 --char 1b; sleep 0.8; shot 34-after-e-gold
    check "after E: Open in Editor is gold" "Return opens $size in the editor after 10 s." "$(sentence)"
    key 17 --char 74
    key 36 --char 0d; sleep 1.5
    check "Return after E: the overlay left" '' "$(sentence)"
    check "Return after E: the editor" yes "$(probe glance-has 'Copy Image')"
    quit_glance
    start_capture; select_region
    key 17 --char 74; key 17 --char 74; key 17 --char 74
    key 35 --char 70; sleep 0.8; check "P with a delay: the countdown" '' "$(sentence)"
    key 53 --char 1b; sleep 0.8; shot 35-after-p-gold
    check "after P: Pin to Screen is gold" "Return pins $size to the screen, right where it is after 10 s." "$(sentence)"
    key 17 --char 74
    key 36 --char 0d; sleep 1.2; check "Return after P: pinned" yes "$(probe glance-has 'Click Through')"
    quit_glance
done
guest 'defaults delete -g AppleInterfaceStyle 2>/dev/null || true'

for bundle in app.richos.richglance app.richos.test.capturepattern; do
    pid=$(probe app-pid "$bundle" || true)
    if [ -n "$pid" ] && [ "$pid" != 0 ]; then guest kill "$pid" || true; fi
done
sleep 1
for bundle in app.richos.richglance app.richos.test.capturepattern; do
    left=$(probe app-pid "$bundle" || true)
    if [ "$left" = 0 ]; then printf 'quit %s: gone\n' "$bundle"; else printf 'quit %s: still running pid %s\n' "$bundle" "$left"; exit 1; fi
done
printf 'failures: %s\n' "$fails"
test "$fails" -eq 0
