#!/bin/bash
# RichGlance scrolling capture of long pages in Safari and Chrome, the way a person does it, in one
# disposable, muted macOS guest.
#
#   glance-browser-scroll-walk.sh <RichFiles.app> <out-dir> <scenario> [<scenario> ...]
#
#   scenario = BROWSER:PAGE:MODE:ENDING[:OPTION,OPTION...]
#     BROWSER  safari | chrome (Chrome is installed in the guest from GLANCE_CHROME_DMG, or downloaded)
#     PAGE     article | sticky (glance-browser-article.html, plain or with a blurred sticky header)
#              | file (the HTML file GLANCE_PAGE_FILE, opened from disk; GLANCE_PAGE_EXPECT, when
#              given, lists the start of its lines that appear once, in order, for the check)
#              | wiki (a real Wikipedia article over the guest's network)
#     MODE     down | right | both | manual (Auto Scroll Down, Right, Down and Right; Scroll Manually)
#     ENDING   end (automatic scrolling runs to the page's end) | stop (Stop pressed while it scrolls)
#              | cancel (Cancel pressed while it scrolls)
#     OPTION   inset: the selection stops 24 points short of the page area's right side, leaving out
#                its scroll bar (without it the selection takes the whole page area, as a hand does)
#              middle: the page is scrolled to its middle (GLANCE_MIDDLE_STEPS wheel steps of 120
#                points, 80 by default) before the capture, which must then hold the page from there to
#                its end: its first entry is the first one on screen before the capture (read from the
#                screenshot taken then), or the one above it cut by the selection's edge
#              up: by hand the page is scrolled up instead of down (with middle: from the middle to its
#                top), so the picture must hold the page's first entry; with limit=N and
#                continue=manual the picture fills on the way up, part 2 goes on upward, and the two
#                are read back with part 2 above part 1; the picture must also reach down to what was
#                on screen before the capture
#              toofast: by hand, after a few steps the page jumps 3000 points at once: the bar must say
#                "Too fast. Scroll back up a little.", and Stop then gives the picture up to there
#              switch: while it scrolls by itself another app (Finder) is brought to the front: the
#                capture must end with the picture so far and say which app
#              cancel2: with limit=N and continue=…, part 2 is canceled with Esc: part 1 must still be there
#              area=WxH: the selection is W × H points in the middle of the page area instead of the
#                whole of it (170x130 is the smallest that shows the arrows); the picture is not read back.
#                area=WxH+X+Y puts its top left corner X, Y points inside the page area's (over the names
#                of the entries of GLANCE_PAGE_FILE, say): that picture is read back, every entry it
#                holds once and in order, and must have grown past the selection
#              arrow: the way is chosen by a click on its arrow on the area, in the middle of the arrow,
#                and the bar must then name that way
#              keys: the way is chosen as a hand on the keyboard does, S then Return (manual: S, three
#                presses of the down arrow, Return), with a screenshot of the four ways and their arrows;
#                on the result → walks the gold to each button, ← back, then Space forward and
#                Shift-Space back, each stop checked against the sentence round 120.2 gives that button
#              grantlater: the first-ever automatic scroll, with RichGlance not yet allowed to scroll
#                (its Accessibility and event-posting grants removed before the scenario): the bar must
#                ask "Allow RichGlance to scroll for you"; Return (Open System Settings, gold) opens the
#                list, the walk turns on RichGlance's switch there as a person does (the switch, then the
#                guest's admin password) and the capture must carry on scrolling by itself
#              limit=N: the debug build's picture limit is set to N pixels for this scenario
#                (RichGlanceScrollingPictureLimitForTesting), so a page longer than that reaches it
#              continue=auto | continue=manual: at the limit, part 1 is copied and pulled back, part 2
#                is captured with Continue with Auto Scroll (Return) or Continue Manually (M) and
#                pulled back, and the two parts are read back as one picture
#
# Each scenario opens the page in the browser, sizes the window to 1400 × 1020 at the top left of the
# guest's 1680 × 1050 display, opens RichGlance's capture, drags a selection over the whole page area
# (its scroll bar included, as a hand does), chooses Scrolling Capture… and the mode, and ends the way
# ENDING says. Every stage is a screenshot named <n>-<scenario>-<stage>.png in <out-dir>; the panel's
# words are kept; a result is copied with Copy Image, pulled back as <scenario>-result.png and, on the
# article pages, read back by glance-browser-check.swift (whole for `end`, partial for `stop`).
# GLANCE_LIMITS="WIDTH HEIGHT ..." first runs glance-image-limits.swift in the guest (limits.txt): how
# tall a picture of that width can be before ImageIO, the pasteboard or drawing it stops it, and the
# memory it took. TESTVM_DISPLAY=3360x2100px asks for a 2x guest display. GLANCE_DARK=1 walks it in Dark.
# GLANCE_KEEP_FRAMES=1 has the debug build keep every view it stitches (<scenario>-frames.tgz), each
# named with what the stitcher made of it, to replay through the stitcher on the host.
# One scenario failing does not stop the others. summary.txt has one line per scenario, starting PASS
# or FAIL. EXIT STATUS: 0 only when every scenario passed: the capture started, ended the way ENDING
# says, and every picture read back passed. The guest apps are quit by pid, checked gone, and the clone
# is removed even after a failure.
set -euo pipefail
T="$(cd "$(dirname "$0")" && pwd)"
usage='usage: glance-browser-scroll-walk.sh <RichFiles.app> <out-dir> BROWSER:PAGE:MODE:ENDING ...'

if [ "${1:-}" != --guest ]; then
    APP="${1:?$usage}"
    OUT="${2:?$usage}"
    shift 2
    [ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }
    chrome=no
    for scenario in "$@"; do
        IFS=: read -r browser page mode ending options <<< "$scenario"
        IFS=, read -r -a chosen <<< "${options:-}"
        for option in ${chosen[@]+"${chosen[@]}"}; do
            case "$option" in inset|middle|keys|arrow|up|toofast|switch|cancel2|grantlater|area=[0-9]*x[0-9]*|limit=[0-9]*|continue=auto|continue=manual) ;;
                *) echo "unknown option $option in $scenario" >&2; exit 2 ;; esac
        done
        case "$browser" in safari) ;; chrome) chrome=yes ;; *) echo "unknown browser in $scenario" >&2; exit 2 ;; esac
        case "$page" in article|sticky|wiki) ;; file) [ -f "${GLANCE_PAGE_FILE:-}" ] || { echo "page file needs GLANCE_PAGE_FILE" >&2; exit 2; } ;; *) echo "unknown page in $scenario" >&2; exit 2 ;; esac
        case "$mode" in down|right|both|manual) ;; *) echo "unknown mode in $scenario" >&2; exit 2 ;; esac
        case "$ending" in end|stop|cancel) ;; *) echo "unknown ending in $scenario" >&2; exit 2 ;; esac
        if [ "$mode" = manual ] && [ "$ending" = end ]; then echo "manual capture ends with stop or cancel: $scenario" >&2; exit 2; fi
    done
    [ "$(basename "$APP")" = RichFiles.app ] && [ -d "$APP" ] || { echo "not a RichFiles.app: $APP" >&2; exit 2; }
    mkdir -p "$OUT"
    OUT="$(cd "$OUT" && pwd)"
    WORK="$(mktemp -d "${TMPDIR:?}/glance-browser-walk.XXXXXX")"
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
    xcrun swiftc -O -o "$WORK/check" "$T/glance-browser-check.swift"
    if [ -n "${GLANCE_LIMITS:-}" ]; then
        xcrun swiftc -O -target arm64-apple-macosx13.0 -o "$WORK/limits" "$T/glance-image-limits.swift"
        printf '%s\n' "$GLANCE_LIMITS" > "$WORK/limits.args"
    fi
    cp "$T/glance-browser-article.html" "$WORK/article.html"
    { echo 'A field guide to long pages'; for n in $(seq 1 60); do echo "Paragraph $n."; done; echo 'End of the article.'; } > "$WORK/article.expect"
    if [ -n "${GLANCE_PAGE_FILE:-}" ]; then cp "$GLANCE_PAGE_FILE" "$WORK/page.html"; fi
    if [ -n "${GLANCE_PAGE_EXPECT:-}" ]; then cp "$GLANCE_PAGE_EXPECT" "$WORK/page.expect"; fi
    ditto -c -k --keepParent "$APP" "$WORK/app.zip"
    if [ "$chrome" = yes ]; then
        if [ -n "${GLANCE_CHROME_DMG:-}" ]; then cp "$GLANCE_CHROME_DMG" "$WORK/googlechrome.dmg"
        else curl -fsSL -o "$WORK/googlechrome.dmg" https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg; fi
    fi
    python3 "$T/slots.py" run --wait "${GLANCE_WALK_WAIT:-1800}" --purpose "RichGlance browser scrolling capture walk" -- \
        bash "$0" --guest "$WORK" "$OUT" "$@" 2>&1 | tee "$OUT/walk.log"
    exit "${PIPESTATUS[0]}"
fi

# The guest part, inside a held slot.
work="$2"
evidence="$3"
shift 3
# shellcheck source=lib.sh
. "$T/lib.sh"
preflight_tart
vm="glance-web-$(/usr/bin/uuidgen | cut -c1-8 | tr '[:upper:]' '[:lower:]')"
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
step=0
shot() { step=$((step+1)); "$T/shot.sh" "$vm" "$evidence/$(printf %02d "$step")-$name-$1.png" >/dev/null || true; }
# Wait until a probe answers as expected, at most $tries quarter seconds.
wait_for() {
    local expected="$1" tries="$2" actual; shift 2
    for _ in $(seq 1 "$tries"); do
        actual=$(probe "$@" 2>/dev/null || true)
        if [ "$actual" = "$expected" ]; then return 0; fi
        probe approve-capture-reminder >/dev/null 2>&1 || true
        sleep 0.25
    done
    printf '  waited for %s = %s, got %s\n' "$*" "$expected" "$actual"
    return 1
}
quit_bundle() {
    local pid
    pid=$(probe app-pid "$1" 2>/dev/null || echo 0)
    if [ -n "$pid" ] && [ "$pid" != 0 ]; then guest kill "$pid" || true; fi
    wait_for 0 40 app-pid "$1"
}
# A click with the real mouse on a RichGlance control, as a hand makes it, so the pointer is where a
# hand leaves it; an accessibility press only when the control has no frame.
click() {
    local at
    at=$(probe glance-center "$1" 2>/dev/null || true)
    if [ -n "$at" ] && "$T/pointer-drag.sh" "$vm" "$at" "$at" --as-is >/dev/null 2>&1; then return 0; fi
    printf '  pressed %s through accessibility\n' "$1"
    probe glance-press "$1"
}
# The panel's own words: every text in RichGlance's windows but the window title.
panel_text() {
    sed -n "s/.*AXStaticText .* value='\([^']*\)'.*/\1/p" "$evidence/$name-panel-$1.txt" 2>/dev/null | grep -v '^Scrolling Capture$' | tr '\n' ' ' || true
}
panel_words() {
    # The panel's words at stage $1, from RichGlance's own accessibility tree.
    "$T/ax.sh" "$vm" tree --app RichGlance --depth 9 2>/dev/null > "$evidence/$name-panel-$1.txt" || true
}

guest /usr/bin/sw_vers -productVersion
guest --push "$work/fixture.zip" /Users/admin/fixture.zip
guest --push "$work/app.zip" /Users/admin/walk-app.zip
guest --push "$work/article.html" /Users/admin/glance-article.html
if [ "${GLANCE_DARK:-}" = 1 ]; then
    # Dark appearance for the whole disposable guest, before any app opens. The default alone takes
    # effect only at the next login (measured: the walk's screenshots stayed light), so System Events
    # switches the running session too, and the walk stops if it did not.
    guest /usr/bin/defaults write -g AppleInterfaceStyle Dark
    "$T/ax.sh" "$vm" 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1 || true
    # ax.sh also prints its timings as JSON lines ({"ax_timing": true, ...}); the answer is the line
    # that reads true or false.
    dark=$("$T/ax.sh" "$vm" 'tell application "System Events" to tell appearance preferences to return dark mode' 2>&1 | grep -E '^(true|false)$' | tail -1 || true)
    printf 'guest dark mode: %s\n' "$dark"
    [ "$dark" = true ] || die "the guest did not switch to Dark ($dark)"
fi
guest /usr/sbin/system_profiler SPDisplaysDataType | grep -E 'Resolution|Retina|UI Looks' || true
if [ -f "$work/limits" ]; then
    guest --push "$work/limits" /Users/admin/glance-image-limits
    # shellcheck disable=SC2046  # the widths and heights are separate words
    guest /Users/admin/glance-image-limits $(cat "$work/limits.args") 2>&1 | tee "$evidence/limits.txt" || true
fi
if [ -f "$work/page.html" ]; then guest --push "$work/page.html" /Users/admin/glance-page.html; fi
guest 'mkdir -p ~/Applications; ditto -x -k ~/fixture.zip ~/Applications; ditto -x -k ~/walk-app.zip ~/Applications'
viewer=/Users/admin/Applications/RichFiles.app/Contents/Applications/RichGlance.app
guest codesign --verify --deep --strict "$viewer"
guest /usr/bin/defaults read "$viewer/Contents/Info.plist" CFBundleShortVersionString
guest_ssh "$vm" /usr/bin/python3 - < "$T/capture-consent.py"
if [ -f "$work/googlechrome.dmg" ]; then
    guest --push "$work/googlechrome.dmg" /Users/admin/googlechrome.dmg
    # shellcheck disable=SC2016  # $mount and $NF are the guest shell's, expanded there
    guest 'mount=$(hdiutil attach -nobrowse -readonly ~/googlechrome.dmg | awk -F"\t" "/Volumes/ {print \$NF}" | tail -1); cp -R "$mount/Google Chrome.app" /Applications/ && hdiutil detach "$mount" >/dev/null'
fi

# Disposable guest only: the test grants a person gives RichGlance (Screen Recording, Accessibility
# and event posting for automatic scrolling). The host's TCC is out of scope.
for guest_app in "$viewer" "${viewer%/Contents/Applications/*}"; do
    guest /bin/bash -s -- "$guest_app" <<'GRANT'
set -euo pipefail
app="$1"
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
requirement=$(/usr/bin/codesign -d -r- "$app" 2>&1 | sed -n 's/^#* *designated => //p')
test -n "$requirement"
record=$(mktemp -d)
trap 'rm -rf "$record"' EXIT
/usr/bin/csreq -r "=$requirement" -b "$record/requirement"
blob=$(xxd -p "$record/requirement" | tr -d '\n')
for service in kTCCServiceScreenCapture kTCCServiceAccessibility kTCCServicePostEvent; do
    sql="INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier_type,indirect_object_identifier,flags,last_modified) VALUES ('$service','$id',0,2,3,1,X'$blob',0,'UNUSED',0,strftime('%s','now'));"
    sudo -n /usr/bin/sqlite3 -cmd ".timeout 5000" '/Library/Application Support/com.apple.TCC/TCC.db' "$sql"
    if [ -f "$HOME/Library/Application Support/com.apple.TCC/TCC.db" ]; then
        sudo -n /usr/bin/sqlite3 -cmd ".timeout 5000" "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "$sql"
    fi
done
printf 'Seeded guest capture grants for %s\n' "$id"
GRANT
done
guest 'sudo -n /usr/bin/killall tccd || true'

chrome_app='/Applications/Google Chrome.app'
guest --push "$T/hid-key.py" /Users/admin/hid-key.py
# A key pressed the way a hardware keyboard presses it (hid-key.py, key codes as macOS numbers them).
key() { guest /usr/bin/python3 /Users/admin/hid-key.py "$@" >/dev/null; }
KEY_S=1 KEY_M=46 KEY_1=18 KEY_ESC=53 KEY_RETURN=36 KEY_DOWN=125 KEY_UP=126 KEY_LEFT=123 KEY_RIGHT=124 KEY_SPACE=49
# Read one picture (or parts joined by +) back against the page's lines; prints the checker's last line.
read_back() {
    local pictures="$1" how="$2" out="$3"
    if [ -z "$expect" ]; then echo 'not checked'; return 0; fi
    # A capture from the middle must begin with what was on screen: the screenshot taken before it says what.
    # shellcheck disable=SC2086
    "$work/check" "$pictures" "$expect" "$how" ${page_shot:+start="$page_shot"} > "$out" 2>&1 || true
    tail -1 "$out"
}
# Copy Image on the panel and pull the picture the clipboard holds.
pull_copy() {
    rm -f "$1"
    # The clipboard is emptied first, so only the picture this Copy Image put there can be read back.
    guest "printf '' | /usr/bin/pbcopy" || return 1
    click 'Copy Image' || return 1
    # Round 120: "Copied W × H px", back in the app, for the scenario that walks the keys.
    case "$name" in *-keys*) sleep 0.4; shot copied ;; esac
    sleep 1.5
    probe clipboard-write /Users/admin/scroll-result.png && guest --pull /Users/admin/scroll-result.png "$1"
}
size_of() { sips -g pixelWidth -g pixelHeight "$1" | awk '/pixel/ {print $2}' | paste -sd x -; }
# Wait for a RichGlance control or words, at most $2 quarter seconds.
appears() { wait_for yes "$2" glance-has "$1"; }

run_scenario() {
    local browser="$1" page="$2" mode="$3" ending="$4" options=",${5:-},"
    local bundle url title instructions selection area expect='' x y w h result=none message='' check='not checked'
    local verdict=PASS reasons='' limit='' continuing='' how approver='' fallback='' page_shot='' box='' cancel_pressed
    case "$browser" in safari) bundle=com.apple.Safari ;; chrome) bundle=com.google.Chrome ;; esac
    case "$page" in
        article) url='file:///Users/admin/glance-article.html'; expect="$work/article.expect" ;;
        sticky) url='file:///Users/admin/glance-article.html?sticky'; expect="$work/article.expect" ;;
        file) url='file:///Users/admin/glance-page.html'; if [ -f "$work/page.expect" ]; then expect="$work/page.expect"; fi ;;
        wiki) url='https://en.wikipedia.org/wiki/Moon' ;;
    esac
    case "$options" in *,limit=*) limit="${options#*,limit=}"; limit="${limit%%,*}" ;; esac
    case "$options" in *,continue=auto,*) continuing=auto ;; *,continue=manual,*) continuing=manual ;; esac
    local corner=''
    case "$options" in *,area=*) box="${options#*,area=}"; box="${box%%,*}" ;; esac
    case "$box" in *+*+*) corner="${box#*+}"; box="${box%%+*}" ;; ?*) expect='' ;; esac
    fail() { verdict=FAIL; reasons="$reasons $1;"; }
    printf '\n=== %s\n' "$name"
    quit_bundle app.richos.richglance || true
    if [ -n "$limit" ]; then guest /usr/bin/defaults write app.richos.richglance RichGlanceScrollingPictureLimitForTesting -int "$limit"
    else guest /usr/bin/defaults delete app.richos.richglance RichGlanceScrollingPictureLimitForTesting 2>/dev/null || true; fi
    if [ "${GLANCE_KEEP_FRAMES:-}" = 1 ]; then
        # The debug build keeps every view it stitches, pulled back as <scenario>-frames.tgz.
        guest /usr/bin/defaults write app.richos.richglance RichGlanceScrollingFramesForTesting "/Users/admin/frames/$name"
    fi
    if [ "$browser" = safari ]; then guest open -a Safari "$url"
    else guest open -a "$chrome_app" --args --no-first-run --no-default-browser-check --use-mock-keychain --disable-sync "$url"; fi
    wait_for "$bundle" 60 front || { probe approve-capture-reminder >/dev/null || true; }
    probe place "$bundle" 0 25 1400 1020 || true
    sleep 4
    area=$(probe webarea "$bundle" 2>&1 || true)
    case "$area" in [0-9]*) ;; *) printf '  page area by accessibility: %s\n' "$area"; area='' ;; esac
    if [ -z "$area" ] && [ "$browser" = chrome ]; then
        # Chrome right after its first start answers no accessibility client of ours. Size its window
        # through System Events and take the page as the window below Chrome's 88-point tab strip
        # and toolbar.
        local frame
        frame=$("$T/ax.sh" "$vm" 'tell application "System Events" to tell process "Google Chrome"
set position of window 1 to {0, 25}
set size of window 1 to {1400, 1020}
delay 0.5
set p to position of window 1
set s to size of window 1
return ((item 1 of p) as text) & " " & ((item 2 of p) as text) & " " & ((item 1 of s) as text) & " " & ((item 2 of s) as text)
end tell' 2>&1 | grep -E '^-?[0-9]+ -?[0-9]+ [0-9]+ [0-9]+$' | tail -1 || true)
        printf '  Chrome window through System Events: %s\n' "$frame"
        read -r x y w h <<< "$frame"
        if [ -n "${h:-}" ]; then area="$x $((y + 88)) $w $((h - 88))"; fi
        sleep 1
    fi
    read -r x y w h <<< "$area"
    if [ -z "${h:-}" ]; then printf 'FAIL %s: page area not found\n' "$name" >> "$evidence/summary.txt"; shot no-page; return 0; fi
    printf '  page area %s\n' "$area"
    local right=2 cx=$((x + w / 2)) cy=$((y + h / 2))
    case "$options" in *,inset,*) right=24 ;; esac
    case "$options" in *,middle,*)
        # The page in the middle, scrolled there by a hand before the capture.
        for _ in $(seq 1 "${GLANCE_MIDDLE_STEPS:-80}"); do probe scroll "$cx" "$cy" -120 0; sleep 0.05; done
        sleep 1 ;;
    esac
    shot page
    case "$options" in *,middle,*) page_shot="$evidence/$(printf %02d "$step")-$name-page.png" ;; esac
    case "$options" in *,grantlater,*)
        # Not yet allowed to scroll: RichGlance's Accessibility and event-posting grants are taken away.
        guest /bin/bash -s -- "$viewer" <<'REVOKE'
set -euo pipefail
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")
for db in '/Library/Application Support/com.apple.TCC/TCC.db' "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
    [ -f "$db" ] || continue
    sudo -n /usr/bin/sqlite3 -cmd ".timeout 5000" "$db" "DELETE FROM access WHERE client='$id' AND service IN ('kTCCServiceAccessibility','kTCCServicePostEvent');"
done
sudo -n /usr/bin/killall tccd || true
printf 'Removed the scrolling grants for %s\n' "$id"
REVOKE
        sleep 2 ;;
    esac
    local origin id
    origin=$(probe app-pid "$bundle")
    id=$(uuidgen | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2016  # $HOME, $1 and $2 are the guest shell's, expanded there
    guest /bin/bash -c 'dir="$HOME/Library/Application Support/app.richos.richglance/Capture Requests"; umask 077; mkdir -p "$dir"; printf "%s" "$2" > "$dir/$1"' bash "$id" "$origin"
    guest open -g -a "$viewer" "richglance-capture://request/$id" --args --capture-request
    # macOS asks now and then whether RichGlance may keep reading the screen; a person answers Allow.
    # Answered here every half second for the whole scenario, so the question never sits on the page.
    ( while :; do probe approve-capture-reminder >/dev/null 2>&1 || true; sleep 0.5; done ) &
    approver=$!
    local display=''
    for _ in $(seq 1 80); do
        display=$(probe selection 2>/dev/null || true)
        case "$display" in Display*) break ;; esac
        probe approve-capture-reminder >/dev/null 2>&1 || true
        sleep 0.25
    done
    if [ "${display#Display}" = "$display" ]; then
        shot no-overlay
        printf 'FAIL %s: the capture overlay did not open\n' "$name" >> "$evidence/summary.txt"
        kill "$approver" 2>/dev/null || true
        return 0
    fi
    # The whole page area, scroll bar included, dragged from its top left to its bottom right; or a box
    # of the size asked for in its middle.
    local from="$((x+2)),$((y+2))" to="$((x+w-right)),$((y+h-2))"
    if [ -n "$corner" ]; then
        from="$((x + ${corner%+*})),$((y + ${corner#*+}))"
        to="$((x + ${corner%+*} + ${box%x*})),$((y + ${corner#*+} + ${box#*x}))"
    elif [ -n "$box" ]; then
        from="$((cx - ${box%x*} / 2)),$((cy - ${box#*x} / 2))"
        to="$((cx - ${box%x*} / 2 + ${box%x*})),$((cy - ${box#*x} / 2 + ${box#*x}))"
    fi
    for _ in 1 2 3; do
        "$T/pointer-drag.sh" "$vm" "$from" "$to" --step 45 --pause 0.02 --rest 0.1 --app RichGlance >/dev/null 2>&1 ||
            probe drag "${from%,*}" "${from#*,}" "${to%,*}" "${to#*,}"
        selection=$(probe selection 2>/dev/null || true)
        case "$selection" in Crop*) break ;; esac
    done
    printf '  selection %s\n' "$selection"
    shot selection
    case "$mode" in
        manual) title='Scroll Manually'; instructions='Scroll the page now.' ;;
        down) title='Auto Scroll Down'; instructions='Scrolling down by itself…' ;;
        # A page that does not scroll sideways says so and goes on with what the user scrolls.
        right) title='Auto Scroll Right'; instructions='Scrolling right by itself…'; fallback='This did not scroll right by itself.' ;;
        both) title='Auto Scroll Down and Right'; instructions='Scrolling down and right by itself…' ;;
    esac
    case "$options" in
        *,keys,*)
            # S opens the four ways with their arrows on the area; Return starts the gold one.
            key "$KEY_S"
            appears 'Auto Scroll Down' 20 || fail 'S did not open the four ways'
            shot ways
            panel_words ways
            local arrow
            arrow=$(probe glance-center 'Auto Scroll Right arrow' 2>/dev/null || true)
            if [ -n "$arrow" ]; then
                # The pointer on the → arrow moves the gold there; ↑ brings it back to Auto Scroll Down.
                probe move "${arrow%,*}" "${arrow#*,}"
                sleep 0.6
                shot arrow-pointed-at
                key "$KEY_UP"
            else
                fail 'no arrows on the area'
            fi
            if [ "$mode" = manual ]; then key "$KEY_DOWN" --times 3; fi
            key "$KEY_RETURN"
            ;;
        *)
            click 'Scrolling Capture…' || true
            appears "$title" 20 || true
            shot menu
            case "$options" in
                *,arrow,*)
                    # A click in the middle of the way's arrow on the area starts that way at once.
                    appears "$title arrow" 8 || fail "no $title arrow on the area"
                    click "$title arrow" || true ;;
                *) click "$title" || true ;;
            esac
            ;;
    esac
    case "$options" in *,grantlater,*)
        if appears 'Allow RichGlance to scroll for you' 40; then
            shot asking
            panel_words asking
            # Open System Settings is gold: Return opens the list.
            key "$KEY_RETURN"
            sleep 4
            # macOS's own prompt may come up too; its Open System Settings goes to the same list.
            "$T/ax.sh" "$vm" click --app universalAccessAuthWarn --title 'Open System Settings' >/dev/null 2>&1 || true
            sleep 3
            shot settings-open
            # The bar waits for the switch; nothing scrolls before it is on.
            appears 'Waiting for the RichGlance switch in System Settings…' 20 || fail 'the bar did not wait for the RichGlance switch'
            panel_words waiting
            local switch
            switch=$( { "$T/ax.sh" "$vm" find --app 'System Settings' --role AXStaticText --value RichGlance --json 2>/dev/null || true
                        "$T/ax.sh" "$vm" find --app 'System Settings' --role AXCheckBox --value 0 --json 2>/dev/null || true; } |
                      python3 "$T/glance-switch-row.py" || true)
            if [ -n "$switch" ]; then
                printf '  RichGlance switch at %s\n' "$switch"
                "$T/pointer-drag.sh" "$vm" "$switch" "$switch" --as-is >/dev/null 2>&1 || true
                sleep 3
                shot password-asked
                "$T/ax.sh" "$vm" 'tell application "System Events" to keystroke "admin"' >/dev/null 2>&1 || true
                sleep 0.5
                key "$KEY_RETURN"
                sleep 2
                shot switch-on
                # The switch on RichGlance's row now reads on.
                if ! { "$T/ax.sh" "$vm" find --app 'System Settings' --role AXStaticText --value RichGlance --json 2>/dev/null || true
                       "$T/ax.sh" "$vm" find --app 'System Settings' --role AXCheckBox --value 1 --json 2>/dev/null || true; } |
                     python3 "$T/glance-switch-row.py" >/dev/null 2>&1; then
                    fail 'the RichGlance switch did not turn on'
                fi
            else
                fail 'no RichGlance switch in System Settings'
                "$T/ax.sh" "$vm" tree --app 'System Settings' --depth 12 > "$evidence/$name-settings.txt" 2>&1 || true
            fi
        else
            fail 'the first automatic scroll did not ask to be allowed'
        fi ;;
    esac
    local started=$SECONDS begun=no
    for _ in $(seq 1 40); do
        if [ "$(probe glance-has "$instructions" 2>/dev/null || true)" = yes ]; then begun=yes; break; fi
        if [ -n "$fallback" ] && [ "$(probe glance-has "$fallback" 2>/dev/null || true)" = yes ]; then begun=yes; break; fi
        sleep 0.25
    done
    if [ "$begun" != yes ]; then
        shot no-start
        panel_words no-start
        printf 'FAIL %s: capture did not start; panel: %s\n' "$name" "$(panel_text no-start)" >> "$evidence/summary.txt"
        quit_bundle app.richos.richglance || true
        quit_bundle "$bundle" || true
        kill "$approver" 2>/dev/null || true
        return 0
    fi
    sleep 1.5
    shot scrolling
    panel_words scrolling
    manual_scroll() {
        # A hand turning the wheel down, or up (GLANCE_MANUAL_STEPS steps of 120 points, 190 by default).
        local count="${GLANCE_MANUAL_STEPS:-190}" turn=-120 n
        if [ "$ending" = cancel ]; then count=4; fi
        case "$options" in *,up,*) turn=120 ;; esac
        # The hand is on the page first: a real move, so what lights up under it follows the pointer.
        probe move "$cx" "$cy"
        sleep 0.3
        for n in $(seq 1 "$count"); do
            probe scroll "$cx" "$cy" "$turn" 0
            sleep 0.3
            # A hand stops turning when the picture is full and the panel offers the next part.
            if [ -n "$limit" ] && [ $((n % 2)) = 0 ] && [ "$(probe glance-has 'Continue with Auto Scroll' 2>/dev/null || true)" = yes ]; then break; fi
        done
    }
    if [ "$mode" = manual ]; then
        case "$options" in
            *,toofast,*)
                probe move "$cx" "$cy"
                sleep 0.3
                for _ in 1 2 3 4 5 6; do probe scroll "$cx" "$cy" -120 0; sleep 0.3; done
                # More than a screen in one jump.
                probe scroll "$cx" "$cy" -3000 0
                appears 'Too fast. Scroll back up a little.' 20 || fail 'the bar did not say Too fast after a jump'
                shot too-fast
                panel_words too-fast ;;
            *) manual_scroll ;;
        esac
        shot scrolled
    else
        case "$options" in *,switch,*)
            # Another app comes to the front while it scrolls by itself.
            sleep 2
            guest open -a Finder ;;
        esac
        case "$ending" in stop) sleep 5 ;; cancel) sleep 3 ;; end) ;; esac
    fi
    case "$ending" in
        stop) click Stop || true ;;
        cancel) if click Cancel; then cancel_pressed=yes; else cancel_pressed=no; fi ;;
    esac
    # The panel ends with an image (Copy Image), the one refusal (Try Again) or nothing after Cancel.
    wait_outcome() {
        local control
        outcome=running
        if [ "$ending" = cancel ] && [ "$cancel_pressed" != yes ]; then
            outcome=cancel-press-failed
            return
        fi
        for _ in $(seq 1 240); do
            probe approve-capture-reminder >/dev/null 2>&1 || true
            # After Cancel the bar is gone; RichGlance may have quit with it.
            if [ "$ending" = cancel ]; then
                outcome=unobserved
                if control=$(probe glance-observe Stop 'Copy Image' 'Try Again' 'Try Again…' 2>/dev/null); then
                    case "$control" in
                        absent) outcome=canceled; break ;;
                        'Copy Image') outcome=image; break ;;
                        'Try Again'|'Try Again…') outcome=refused; break ;;
                        Stop) outcome=running ;;
                    esac
                fi
            else
                if [ "$(probe glance-has 'Copy Image' 2>/dev/null || true)" = yes ]; then outcome=image; break; fi
                if [ "$(probe glance-has 'Try Again' 2>/dev/null || true)" = yes ]; then outcome=refused; break; fi
            fi
            sleep 0.7
        done
    }
    local outcome
    wait_outcome
    local seconds=$((SECONDS - started))
    sleep 0.5
    shot ended
    panel_words ended
    message=$(panel_text ended)
    # What the picture must hold: from the top the whole page, from the middle its rest; Stop while it
    # scrolls by itself a stretch of it, every line once and in order.
    case "$options" in *,up,*) how='head' ;; *,middle,*) how='tail' ;; *) how='whole' ;; esac
    if [ "$ending" = stop ] && [ "$mode" != manual ]; then how=partial; fi
    # Only a jump the walk made on purpose may end in "too fast".
    case "$options" in *,toofast,*) ;; *)
        case "$message" in *'got too fast to follow'*) fail 'the result says the scrolling got too fast' ;; esac ;;
    esac
    case "$options" in
        *,toofast,*) how=partial
            case "$message" in *'got too fast to follow'*) ;; *) fail 'the result does not say the scrolling got too fast' ;; esac ;;
        *,switch,*) how=partial
            case "$message" in *'when you switched to'*) ;; *) fail 'the result does not say which app the user switched to' ;; esac ;;
    esac
    if [ "$ending" = cancel ]; then
        [ "$outcome" = canceled ] || fail "Cancel left outcome=$outcome"
    elif [ "$outcome" != image ]; then
        fail "no picture (outcome=$outcome)"
    elif [ -n "$continuing" ]; then
        # Round 120.1: the page is too long for one picture; part 1 is kept and part 2 continues.
        appears 'Continue with Auto Scroll' 8 || fail 'no Continue with Auto Scroll at the maximum'
        shot maximum-reached
        panel_words maximum
        # Round 120.2: → moves the gold to Continue Manually, ← back.
        key "$KEY_RIGHT"; sleep 0.5; shot maximum-gold-on-continue-manually; key "$KEY_LEFT"; sleep 0.3
        pull_copy "$evidence/$name-part-1.png" || fail 'part 1 could not be copied'
        appears 'Continue with Auto Scroll' 8 || fail 'the panel closed after copying part 1'
        if [ "$continuing" = auto ]; then key "$KEY_RETURN"; else key "$KEY_M"; fi
        local part2='Part 2 · Scrolling down by itself…'
        if [ "$continuing" = manual ]; then part2='Part 2 · Scroll the page down now.'; fi
        case "$options" in *,up,*) part2='Part 2 · Scroll the page up now.' ;; esac
        if appears "$part2" 40; then
            sleep 1
            shot part-2-start
            panel_words part-2
            case "$options" in *,cancel2,*)
                # Cancel Part 2 (Esc) throws away part 2 only.
                key "$KEY_ESC"
                appears 'Part 2 canceled. Part 1 is still here.' 20 || fail 'Cancel Part 2 did not come back with part 1'
                sleep 0.5
                shot part-2-canceled
                panel_words part-2-canceled
                message=$(panel_text part-2-canceled)
                result="$(size_of "$evidence/$name-part-1.png")"
                check=$(read_back "$evidence/$name-part-1.png" partial "$evidence/$name-check.txt") ;;
            *)
            if [ "$continuing" = manual ]; then manual_scroll; shot part-2-scrolled; click Stop || true; fi
            wait_outcome
            sleep 0.5
            shot two-pictures-part-2
            panel_words two-pictures
            message=$(panel_text two-pictures)
            pull_copy "$evidence/$name-part-2.png" || fail 'part 2 could not be copied'
            key "$KEY_1"
            sleep 0.8
            shot two-pictures-part-1 ;;
            esac
            if [ "${options#*,cancel2,}" = "$options" ] && [ -f "$evidence/$name-part-1.png" ] && [ -f "$evidence/$name-part-2.png" ]; then
                result="$(size_of "$evidence/$name-part-1.png") + $(size_of "$evidence/$name-part-2.png")"
                # Scrolled up, part 2 is the page above part 1.
                case "$options" in
                    *,up,*) check=$(read_back "$evidence/$name-part-2.png+$evidence/$name-part-1.png" "$how" "$evidence/$name-check.txt") ;;
                    *) check=$(read_back "$evidence/$name-part-1.png+$evidence/$name-part-2.png" "$how" "$evidence/$name-check.txt") ;;
                esac
            fi
        else
            fail "part 2 did not start ($part2)"
            shot part-2-no-start
        fi
        click Done || true
    else
        case "$options" in *,keys,*)
            # Round 120.2: → walks the gold through Open in Editor, Save PNG… and Capture Again; ← back.
            # Each stop is checked against the sentence round 120.2 gives that gold button.
            local said
            for stage in 'gold-on-open-in-editor:Return opens it in the editor.' 'gold-on-save-png:Return saves it as a PNG file.' \
                         'gold-on-capture-again:Return starts over on the same area.'; do
                key "$KEY_RIGHT"; sleep 0.5; shot "${stage%%:*}"; panel_words "${stage%%:*}"
                said=$(panel_text "${stage%%:*}")
                case "$said" in *"${stage#*:}"*) ;; *) fail "→ to ${stage%%:*} did not say: ${stage#*:}" ;; esac
            done
            # ← walks it back one button at a time, each stop checked too.
            for stage in 'left-gold-on-save-png:Return saves it as a PNG file.' 'left-gold-on-open-in-editor:Return opens it in the editor.' \
                         'left-gold-on-copy:Return copies it and takes you back to'; do
                key "$KEY_LEFT"; sleep 0.5; panel_words "${stage%%:*}"
                said=$(panel_text "${stage%%:*}")
                case "$said" in *"${stage#*:}"*) ;; *) fail "← to ${stage%%:*} did not say: ${stage#*:}" ;; esac
            done
            # Space moves it forward and Shift-Space back, as round 119's after-capture bar does.
            key "$KEY_SPACE"; sleep 0.5; shot space-gold-on-open-in-editor; panel_words space-gold-on-open-in-editor
            case "$(panel_text space-gold-on-open-in-editor)" in *'Return opens it in the editor.'*) ;; *) fail 'Space did not move the gold to Open in Editor' ;; esac
            key "$KEY_SPACE" --shift; sleep 0.5; shot shift-space-gold-on-copy; panel_words shift-space-gold-on-copy
            case "$(panel_text shift-space-gold-on-copy)" in *'Return copies it and takes you back to'*) ;; *) fail 'Shift-Space did not move the gold back to Copy Image' ;; esac
            # Round 120: Picture shows: The page only · Everything selected.
            if click 'Everything selected'; then
                sleep 0.8; shot parts-everything-selected; panel_words everything-selected
                click 'The page only' || true
                sleep 0.8; shot parts-page-only
            fi ;;
        esac
        if pull_copy "$evidence/$name-result.png"; then
            result="$(size_of "$evidence/$name-result.png")"
            check=$(read_back "$evidence/$name-result.png" "$how" "$evidence/$name-check.txt")
        else
            fail 'the picture could not be copied'
        fi
        click Done || true
    fi
    case "$check" in PASS*|'not checked') ;; *) fail "read back: $check" ;; esac
    if [ -n "$corner" ] && [ -f "$evidence/$name-result.png" ]; then
        # A small selection that scrolled: the picture is taller than twice the selection.
        local tall
        tall=$(sips -g pixelHeight "$evidence/$name-result.png" | awk '/pixelHeight/ {print $2}')
        [ "${tall:-0}" -gt $((2 * ${box#*x})) ] || fail "the picture did not grow (${tall:-0} px tall)"
    fi
    if [ "$outcome" = refused ]; then click Close || true; fi
    sleep 0.5
    local left
    left=$(probe app-pid app.richos.richglance 2>/dev/null || echo '?')
    printf '%s %s: outcome=%s after %ss; image=%s; check=%s; panel=%s; RichGlance pid after closing=%s;%s\n' \
        "$verdict" "$name" "$outcome" "$seconds" "$result" "$check" "$message" "$left" "$reasons" | tee -a "$evidence/summary.txt"
    quit_bundle app.richos.richglance || true
    quit_bundle "$bundle" || true
    guest /usr/bin/defaults delete app.richos.richglance RichGlanceScrollingPictureLimitForTesting 2>/dev/null || true
    kill "$approver" 2>/dev/null || true
    wait "$approver" 2>/dev/null || true
    if [ "${GLANCE_KEEP_FRAMES:-}" = 1 ]; then
        guest "cd /Users/admin/frames && tar czf /Users/admin/frames-$name.tgz $name" 2>/dev/null &&
            guest --pull "/Users/admin/frames-$name.tgz" "$evidence/$name-frames.tgz" || true
    fi
}

: > "$evidence/summary.txt"
for scenario in "$@"; do
    name="${scenario//:/-}"
    name="${name//,/-}"
    name="${name//=/-}"
    name="${name//+/-}"
    IFS=: read -r -a fields <<< "$scenario"
    run_scenario "${fields[@]}" || printf 'FAIL %s: walk error\n' "$name" >> "$evidence/summary.txt"
done
guest --pull /Users/admin/Library/Logs/RichOS/richfiles-timing.jsonl "$evidence/timing.jsonl" || true
for bundle in app.richos.richglance com.apple.Safari com.google.Chrome; do
    left=$(probe app-pid "$bundle" || true)
    if [ "$left" = 0 ]; then printf 'quit %s: gone\n' "$bundle"
    else guest kill "$left" || true; sleep 1; printf 'quit %s: %s\n' "$bundle" "$(probe app-pid "$bundle" || true)"; fi
done
printf '\n'
cat "$evidence/summary.txt"
# Every scenario must pass.
if grep -q '^FAIL' "$evidence/summary.txt"; then exit 1; fi
