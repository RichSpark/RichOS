#!/bin/bash
# RichGlance scrolling capture of long pages in Safari and Chrome, the way a person does it, in one
# disposable, muted macOS guest.
#
#   glance-browser-scroll-walk.sh <RichFiles.app> <out-dir> <scenario> [<scenario> ...]
#
#   scenario = BROWSER:PAGE:MODE:ENDING[:inset]
#     BROWSER  safari | chrome (Chrome is installed in the guest from GLANCE_CHROME_DMG, or downloaded)
#     PAGE     article | sticky (glance-browser-article.html, plain or with a blurred sticky header)
#              | file (the HTML file GLANCE_PAGE_FILE, opened from disk; GLANCE_PAGE_EXPECT, when
#              given, lists the start of its lines that appear once, in order, for the check)
#              | wiki (a real Wikipedia article over the guest's network)
#     MODE     down | manual
#     ENDING   end (automatic scrolling runs to the page's end) | stop (Stop pressed while it scrolls)
#              | cancel (Cancel pressed while it scrolls)
#     inset    the selection stops 24 points short of the page area's right side, leaving out its
#              scroll bar (without it the selection takes the whole page area, as a hand does)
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
# One scenario failing does not stop the others. summary.txt has one line per scenario. The guest
# apps are quit by pid, checked gone, and the clone is removed even after a failure.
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
        IFS=: read -r browser page mode ending inset <<< "$scenario"
        case "${inset:-}" in ""|inset) ;; *) echo "unknown option in $scenario" >&2; exit 2 ;; esac
        case "$browser" in safari) ;; chrome) chrome=yes ;; *) echo "unknown browser in $scenario" >&2; exit 2 ;; esac
        case "$page" in article|sticky|wiki) ;; file) [ -f "${GLANCE_PAGE_FILE:-}" ] || { echo "page file needs GLANCE_PAGE_FILE" >&2; exit 2; } ;; *) echo "unknown page in $scenario" >&2; exit 2 ;; esac
        case "$mode" in down|manual) ;; *) echo "unknown mode in $scenario" >&2; exit 2 ;; esac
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
    sed -n "s/.*AXStaticText .* value='\([^']*\)'.*/\1/p" "$evidence/$name-panel.txt" 2>/dev/null | grep -v '^Scrolling Capture$' | tr '\n' ' ' || true
}
panel_words() {
    # The panel's words, from RichGlance's own accessibility tree.
    "$T/ax.sh" "$vm" tree --app RichGlance --depth 9 2>/dev/null > "$evidence/$name-panel.txt" || true
}

guest /usr/bin/sw_vers -productVersion
guest --push "$work/fixture.zip" /Users/admin/fixture.zip
guest --push "$work/app.zip" /Users/admin/walk-app.zip
guest --push "$work/article.html" /Users/admin/glance-article.html
if [ "${GLANCE_DARK:-}" = 1 ]; then
    # Dark appearance for the whole disposable guest, before any app opens.
    guest /usr/bin/defaults write -g AppleInterfaceStyle Dark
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
run_scenario() {
    local browser="$1" page="$2" mode="$3" ending="$4" inset="${5:-}" bundle url title instructions selection area expect=''
    local x y w h result=none message='' check='not checked'
    case "$browser" in safari) bundle=com.apple.Safari ;; chrome) bundle=com.google.Chrome ;; esac
    case "$page" in
        article) url='file:///Users/admin/glance-article.html'; expect="$work/article.expect" ;;
        sticky) url='file:///Users/admin/glance-article.html?sticky'; expect="$work/article.expect" ;;
        file) url='file:///Users/admin/glance-page.html'; if [ -f "$work/page.expect" ]; then expect="$work/page.expect"; fi ;;
        wiki) url='https://en.wikipedia.org/wiki/Moon' ;;
    esac
    printf '\n=== %s\n' "$name"
    quit_bundle app.richos.richglance || true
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
    if [ -z "${h:-}" ]; then printf 'RESULT %s: page area not found\n' "$name" >> "$evidence/summary.txt"; shot no-page; return 0; fi
    printf '  page area %s\n' "$area"
    local right=2
    if [ "$inset" = inset ]; then right=24; fi
    shot page
    local origin id
    origin=$(probe app-pid "$bundle")
    id=$(uuidgen | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2016  # $HOME, $1 and $2 are the guest shell's, expanded there
    guest /bin/bash -c 'dir="$HOME/Library/Application Support/app.richos.richglance/Capture Requests"; umask 077; mkdir -p "$dir"; printf "%s" "$2" > "$dir/$1"' bash "$id" "$origin"
    guest open -g -a "$viewer" "richglance-capture://request/$id" --args --capture-request
    local display=''
    for _ in $(seq 1 80); do
        display=$(probe selection 2>/dev/null || true)
        case "$display" in Display*) break ;; esac
        probe approve-capture-reminder >/dev/null 2>&1 || true
        sleep 0.25
    done
    if [ "${display#Display}" = "$display" ]; then
        shot no-overlay
        printf 'RESULT %s: the capture overlay did not open\n' "$name" >> "$evidence/summary.txt"
        return 0
    fi
    # The whole page area, scroll bar included, dragged from its top left to its bottom right.
    for _ in 1 2 3; do
        "$T/pointer-drag.sh" "$vm" "$((x+2)),$((y+2))" "$((x+w-right)),$((y+h-2))" --step 45 --pause 0.02 --rest 0.1 --app RichGlance >/dev/null 2>&1 ||
            probe drag "$((x+2))" "$((y+2))" "$((x+w-right))" "$((y+h-2))"
        selection=$(probe selection 2>/dev/null || true)
        case "$selection" in Crop*) break ;; esac
    done
    printf '  selection %s\n' "$selection"
    shot selection
    click 'Scrolling Capture…' || true
    case "$mode" in
        manual) title='Scroll Manually'; instructions='Scroll the page now.' ;;
        down) title='Auto Scroll Down'; instructions='Scrolling down by itself…' ;;
    esac
    wait_for yes 20 glance-has "$title" || true
    shot menu
    click "$title" || true
    local started=$SECONDS
    if ! wait_for yes 40 glance-has "$instructions"; then
        shot no-start
        panel_words
        message=$(panel_text)
        printf 'RESULT %s: capture did not start; panel: %s\n' "$name" "$message" >> "$evidence/summary.txt"
        return 0
    fi
    sleep 1.5
    shot scrolling
    if [ "$mode" = manual ]; then
        # A hand turning the wheel down to the end of the page (GLANCE_MANUAL_STEPS steps of 120 points).
        local cx=$((x + w / 2)) cy=$((y + h / 2)) count="${GLANCE_MANUAL_STEPS:-150}"
        if [ "$ending" = cancel ]; then count=4; fi
        for _ in $(seq 1 "$count"); do probe scroll "$cx" "$cy" -120 0; sleep 0.3; done
        shot scrolled
    else
        case "$ending" in stop) sleep 5 ;; cancel) sleep 3 ;; end) ;; esac
    fi
    case "$ending" in
        stop) click Stop || true ;;
        cancel) click Cancel || true ;;
    esac
    # The panel ends with an image (Copy Image), a refusal (Try Again…) or the canceled note (Done only).
    local outcome=running
    for _ in $(seq 1 200); do
        probe approve-capture-reminder >/dev/null 2>&1 || true
        if [ "$(probe glance-has 'Copy Image' 2>/dev/null || true)" = yes ]; then outcome=image; break; fi
        if [ "$(probe glance-has 'Try Again' 2>/dev/null || true)" = yes ]; then outcome=refused; break; fi
        if [ "$(probe glance-has 'Try Again…' 2>/dev/null || true)" = yes ]; then outcome=refused; break; fi
        if [ "$ending" = cancel ] && [ "$(probe glance-has Stop 2>/dev/null || true)" = no ]; then outcome=canceled; break; fi
        sleep 0.7
    done
    local seconds=$((SECONDS - started))
    sleep 0.5
    shot ended
    panel_words
    message=$(panel_text)
    if [ "$outcome" = image ]; then
        click 'Copy Image' || true
        sleep 1
        if probe clipboard-write /Users/admin/scroll-result.png && guest --pull /Users/admin/scroll-result.png "$evidence/$name-result.png"; then
            result="$(sips -g pixelWidth -g pixelHeight "$evidence/$name-result.png" | awk '/pixel/ {print $2}' | paste -sd x -)"
            if [ -n "$expect" ]; then
                "$work/check" "$evidence/$name-result.png" "$expect" "$([ "$ending" = end ] || [ "$mode" = manual ] && echo whole || echo partial)" > "$evidence/$name-check.txt" 2>&1 || true
                check=$(tail -1 "$evidence/$name-check.txt")
            fi
        fi
        click Done || true
    elif [ "$outcome" = canceled ]; then
        :
    elif [ "$outcome" = refused ]; then
        click Close || true
    fi
    sleep 0.5
    local left
    left=$(probe app-pid app.richos.richglance 2>/dev/null || echo '?')
    printf 'RESULT %s: outcome=%s after %ss; image=%s; check=%s; panel=%s; RichGlance pid after closing=%s\n' \
        "$name" "$outcome" "$seconds" "$result" "$check" "$message" "$left" | tee -a "$evidence/summary.txt"
    quit_bundle app.richos.richglance || true
    quit_bundle "$bundle" || true
}

: > "$evidence/summary.txt"
for scenario in "$@"; do
    name="${scenario//:/-}"
    IFS=: read -r -a fields <<< "$scenario"
    run_scenario "${fields[@]}" || printf 'RESULT %s: walk error\n' "$name" >> "$evidence/summary.txt"
done
guest --pull /Users/admin/Library/Logs/RichOS/richfiles-timing.jsonl "$evidence/timing.jsonl" || true
for bundle in app.richos.richglance com.apple.Safari com.google.Chrome; do
    left=$(probe app-pid "$bundle" || true)
    if [ "$left" = 0 ]; then printf 'quit %s: gone\n' "$bundle"
    else guest kill "$left" || true; sleep 1; printf 'quit %s: %s\n' "$bundle" "$(probe app-pid "$bundle" || true)"; fi
done
printf '\n'
cat "$evidence/summary.txt"
