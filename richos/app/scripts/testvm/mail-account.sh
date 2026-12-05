#!/usr/bin/env bash
# mail-account.sh — give the guest's Apple Mail an account that can reach nothing and send nothing,
#                   by walking Mail's own account sheet to mail-loopback.py, then (optionally) open
#                   an empty compose window.
#
#   testvm/mail-account.sh <vm> [--compose SUBJECT]
#   testvm/mail-account.sh --help
#
# Runs on the host against a running guest (a walk's VM name from run-walk.py). It pushes
# mail-loopback.py to the guest and starts it as root (it binds 143/993/25/465/587 on 127.0.0.1 and
# trusts its own one-day certificate in the guest's System keychain), opens Mail, chooses Other Mail
# Account, signs in as qa@example.invalid with a password that exists only for this fixture, points
# both servers at 127.0.0.1, presses Done, answers Mail Privacy Protection with "Protect Mail
# activity" and, with --compose, opens `mailto:?subject=SUBJECT`: a draft with no recipient.
# Every message SMTP is offered is answered 554, so nothing leaves the guest.
#
# Prints ONE line on stdout: "mail account: ready" (and "compose: open" with --compose). Exit 1 with
# a sentence on stderr naming the step that did not happen; exit 2 for a bad argument. Nothing
# here touches the host's Mail or keychain: every command runs in the guest through guest.sh/ax.sh,
# and mail-loopback.py itself refuses outside a virtual machine.
#
# Why it exists: Apple Mail opens no compose window without an account. A RichScribe follow-up
# walked this sheet by hand from its report folder; the next walk needed it a second time
# (dictation into a Mail draft) and added it here, with the server beside it.
set -u
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0; fi
VM="${1:-}"
[ -n "$VM" ] && [ "${VM#-}" = "$VM" ] || { echo "mail-account: give the guest's VM name first (see --help)" >&2; exit 2; }
shift
COMPOSE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --compose) [ $# -ge 2 ] && [ -n "$2" ] || { echo "mail-account: --compose needs a subject" >&2; exit 2; }; COMPOSE="$2"; shift 2 ;;
    *) echo "mail-account: unknown argument $1 (see --help)" >&2; exit 2 ;;
  esac
done
T="$(cd "$(dirname "$0")" && pwd)"
G=/Users/admin/mail-loopback
fail() { echo "mail-account: $1" >&2; exit 1; }
gs() { "$T/guest.sh" "$VM" "$@"; }
ax() { "$T/ax.sh" "$VM" "$@" 2>/dev/null; }
# Wait up to $1 seconds for ax find to match the arguments after it.
wait_ax() { local left="$1"; shift; while [ "$left" -gt 0 ]; do ax find "$@" --first | grep -q '^ *AX' && return 0; sleep 1; left=$((left - 1)); done; return 1; }
# The center of the first match, for a press with the real pointer.
center_of() { ax find "$@" --first --json | python3 -c '
import json, sys
for line in sys.stdin:
    if line.startswith("{") and "\"role\"" in line:
        n = json.loads(line)
        if n.get("w"):
            print("%d,%d" % (n["x"] + n["w"] / 2, n["y"] + n["h"] / 2)); break'; }

# The topmost of the two Mail Privacy Protection cards (untitled 442 x 76 buttons): "Protect Mail activity".
privacy_card() { ax find --app Mail --role AXButton --json | python3 -c '
import json, sys
cards = []
for line in sys.stdin:
    if line.startswith("{") and "\"role\"" in line:
        n = json.loads(line)
        if n.get("role") == "AXButton" and not n.get("title") and n.get("w", 0) >= 400 and 60 <= n.get("h", 0) <= 100:
            cards.append(n)
if cards:
    c = min(cards, key=lambda n: n["y"])
    print("%d,%d" % (c["x"] + c["w"] / 2, c["y"] + c["h"] / 2))'; }

gs --push "$T/mail-loopback.py" "$G.py" >/dev/null || fail "mail-loopback.py could not be copied into the guest"
# A second run in the same guest reuses the mailbox it started; only a guest with nothing listening starts one.
if ! gs 'nc -z -w 2 127.0.0.1 993 && nc -z -w 2 127.0.0.1 587' >/dev/null 2>&1; then
  gs "mkdir -p $G && sudo -n /usr/bin/nohup /usr/bin/python3 -B $G.py --dir $G > $G/server.log 2>&1 < /dev/null & sleep 3; nc -z -w 2 127.0.0.1 993 && nc -z -w 2 127.0.0.1 587" >/dev/null 2>&1 \
    || fail "the loopback mailbox is not listening on 993 and 587: $(gs "cat $G/server.log" 2>&1 | tail -3)"
fi
gs 'open -a Mail' >/dev/null || fail "Mail did not open"
if wait_ax 30 --app Mail --title 'Other Account' --role AXRadioButton; then
  xy=$(center_of --app Mail --title 'Other Account' --role AXRadioButton)
  "$T/pointer-drag.sh" "$VM" "$xy" "$xy" --as-is >/dev/null 2>&1 || fail "Other Mail Account could not be pressed"
  sleep 1
  ax click --app Mail --title 'Continue' --role AXButton --first >/dev/null || fail "Continue was not pressable after Other Mail Account"
  wait_ax 20 --app Mail --title 'Email Address:' --role AXTextField || fail "the Add a Mail account form never appeared"
  ax type 'qa@example.invalid' --replace --app Mail --title 'Email Address:' --role AXTextField --first >/dev/null || fail "the email address could not be typed"
  # This password belongs only to the guest's loopback fixture, which accepts any password.
  ax type 'loopback-fixture-only' --app Mail --title 'Password:' --first >/dev/null  # a secure field never reads back its text
  ax click --app Mail --title 'Sign In' --role AXButton --first >/dev/null || fail "Sign In was not pressable on the first form"
  wait_ax 30 --app Mail --title 'User Name:' --role AXTextField || fail "Mail never asked for the servers"
  ax type 'qa' --replace --app Mail --title 'User Name:' --role AXTextField --first >/dev/null || fail "the user name could not be typed"
  ax type '127.0.0.1' --replace --app Mail --title 'text field' --role AXTextField --nth 0 >/dev/null || fail "the incoming server could not be typed"
  ax type '127.0.0.1' --replace --app Mail --title 'text field' --role AXTextField --nth 1 >/dev/null || fail "the outgoing server could not be typed"
  ax click --app Mail --title 'Sign In' --role AXButton --first >/dev/null || fail "Sign In was not pressable on the server form"
  wait_ax 30 --app Mail --title 'Done' --role AXButton || fail "Mail did not accept the loopback servers (no Done)"
  ax click --app Mail --title 'Done' --role AXButton --first >/dev/null || fail "Done was not pressable"
elif ! wait_ax 5 --app Mail --value 'Mail Privacy Protection'; then
  # No chooser: an account must already be there, which the guest's accounts list says.
  gs "sqlite3 ~/Library/Accounts/Accounts4.sqlite \"select count(*) from ZACCOUNT where ZUSERNAME = 'qa@example.invalid';\" | grep -qv '^0$'" >/dev/null 2>&1 \
    || fail "Mail showed neither its account chooser nor an existing loopback account"
fi
# Mail Privacy Protection follows a first account. Its absence is read as absence only when the
# window itself can be read; an unreadable Mail is a failure, never a pass.
if wait_ax 15 --app Mail --value 'Mail Privacy Protection'; then
  xy=$(privacy_card)
  [ -n "$xy" ] || fail "Mail Privacy Protection showed no option card to choose"
  "$T/pointer-drag.sh" "$VM" "$xy" "$xy" --as-is >/dev/null 2>&1 || fail "Protect Mail activity could not be pressed"
  # Continue turns on a moment after the card is chosen.
  pressed=""
  for _ in 1 2 3 4 5 6; do sleep 1; ax click --app Mail --title 'Continue' --role AXButton --first >/dev/null && { pressed=1; break; }; done
  [ -n "$pressed" ] || fail "Continue never became pressable on Mail Privacy Protection"
  sleep 2
  wait_ax 3 --app Mail --value 'Mail Privacy Protection' && fail "Mail Privacy Protection is still on screen after Continue"
else
  wait_ax 5 --app Mail --role AXWindow || fail "Mail's window could not be read after the account sheet"
fi
echo "mail account: ready"
[ -z "$COMPOSE" ] && exit 0
enc=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$COMPOSE")
gs "open -a Mail 'mailto:?subject=$enc'" >/dev/null || fail "the compose window could not be asked for"
wait_ax 20 --app Mail --value "$COMPOSE" --role AXTextField || fail "no compose window with the subject $COMPOSE appeared"
echo "compose: open"
