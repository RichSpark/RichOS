// richdesktop-sweep-click.js — run IN THE GUEST with `osascript -l JavaScript`: one click right after
// a RichDesktop sweep, at the first moment all three swept windows (Mail, Calendar, Notes) are in front
// of the RichDesktop canvas.
//
// It polls the window list every 15 ms for up to 13 s. Once Mail, Calendar and Notes all sit above
// the canvas (and Mail is no longer at a parked size), it clicks the middle of whichever of Mail or
// Notes is NOT frontmost, with real mouse events, and prints one JSON line:
//   {"found":true,"target":"Notes","previous":"Mail","overlay":true,"point":[x,y],"clickTime":ms}
// "overlay" says whether RichDesktop's reveal panel (layer 3, full screen) was still above the
// windows when the click went in: the click then has to pass through it. On a build without that
// panel it is false. {"found":false,...} means the three windows never came in front within 13 s.
// The walker then asks System Events which app is frontmost: it must be "target".
//
// Taken from Codex's flight-click.js (evidence richdesktop-sweep-reveal-20261212-d2f388ce), which
// clicked only while the reveal panel was up; this one clicks at the first moment the windows are in
// front, panel or not, so the same click can be made on a build from before the panel existed.
// Driven by richdesktop-sweep-film.py --click.
ObjC.import('CoreGraphics');
const until = Date.now() + 13000;
let result = {found: false};
while (Date.now() < until) {
    const rows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(17, 0)));
    const big = r => r.kCGWindowOwnerName === 'RichDesktop' && r.kCGWindowBounds.Width > 1750 && r.kCGWindowBounds.Height > 850;
    const canvas = rows.findIndex(r => big(r) && r.kCGWindowLayer === 0);
    const overlay = rows.findIndex(r => big(r) && r.kCGWindowLayer === 3);
    if (canvas > 0) {
        const apps = rows.slice(0, canvas).filter(r => r.kCGWindowLayer === 0 && ['Mail', 'Calendar', 'Notes'].includes(r.kCGWindowOwnerName));
        const mail = apps.find(r => r.kCGWindowOwnerName === 'Mail');
        if (apps.length === 3 && mail && mail.kCGWindowBounds.Height >= 300) {
            const targetName = apps[0].kCGWindowOwnerName === 'Mail' ? 'Notes' : 'Mail';
            const b = apps.find(r => r.kCGWindowOwnerName === targetName).kCGWindowBounds;
            const x = Math.round(b.X + b.Width / 2), y = Math.round(b.Y + b.Height / 2);
            for (const type of [5, 1, 2]) {           // moved, left down, left up
                const e = $.CGEventCreateMouseEvent($(), type, {x, y}, 0);
                $.CGEventSetFlags(e, 0);
                $.CGEventPost(0, e);
                if (type === 1) delay(0.02);
            }
            result = {found: true, target: targetName, previous: apps[0].kCGWindowOwnerName,
                      overlay: overlay >= 0 && overlay < canvas, point: [x, y], clickTime: Date.now() - 20};
            break;
        }
    }
    delay(0.015);
}
JSON.stringify(result);
