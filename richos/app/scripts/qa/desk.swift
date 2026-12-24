// desk.swift: work beside a person on the Mac he is sitting at.
//
// Two walks on the CEO's own Mac went wrong in the same way: a click landed on a tab
// that was his, and a modifier key stayed held after a synthetic Page Down, so the next
// letters ran as shortcuts. This tool looks first and refuses. It clicks only when the
// topmost window at the point belongs to the named app, types only when that app is in
// front, does neither while a modifier key is held or while a person's own hand was on
// the mouse or keyboard a moment ago, and never sends a modifier.
//
// Build once:  swiftc -O desk.swift -o <scratch>/desk
import AppKit
import CoreGraphics
import Foundation

let help = """
desk state                                   the front app, held modifiers, seconds since a person's last input, windows
desk click --owner APP --at X,Y [options]    click at a screen point, only if APP owns the topmost window there
desk drag  --owner APP --from X,Y --to X,Y   press, move, release (a scroll bar), same check at the start point
desk type  --owner APP --file FILE           type the file's text, only while APP is in front (no modifiers are sent)
desk key   --owner APP return|tab|escape|delete

options: --quiet S   a person's input must be at least S seconds old (default 2)
         --wait S    wait up to S seconds for that (default 60)
         --button right   click with the right button (a tab's own menu)
         --window N  the topmost window at the point must be this window number
exit 0 done, 2 usage, 3 refused with a sentence and nothing sent
"""

func say(_ s: String) { print(s) }
func refuse(_ s: String) -> Never { FileHandle.standardError.write(Data(("desk: refused, " + s + "\n").utf8)); exit(3) }
func usage(_ s: String) -> Never { FileHandle.standardError.write(Data(("desk: " + s + "\n" + help + "\n").utf8)); exit(2) }

struct Win { let number: Int, owner: String, pid: Int, layer: Int, box: CGRect }
func windows() -> [Win] {
    let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return raw.compactMap { w in
        guard let n = w["kCGWindowNumber"] as? Int, let o = w["kCGWindowOwnerName"] as? String,
              let p = w["kCGWindowOwnerPID"] as? Int, let l = w["kCGWindowLayer"] as? Int,
              let b = w["kCGWindowBounds"] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
              (w["kCGWindowAlpha"] as? Double ?? 1) > 0 else { return nil }
        return Win(number: n, owner: o, pid: p, layer: l, box: r)
    }
}
func front() -> NSRunningApplication? {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    return NSWorkspace.shared.frontmostApplication
}
func held() -> [String] {
    let f = CGEventSource.flagsState(.combinedSessionState)
    let all: [(CGEventFlags, String)] = [(.maskCommand, "Command"), (.maskShift, "Shift"), (.maskAlternate, "Option"),
                                         (.maskControl, "Control"), (.maskSecondaryFn, "Globe")]
    return all.filter { f.contains($0.0) }.map { $0.1 }
}
// This tool posts at the session tap, so the hardware state counts a person's input only.
func personIdle() -> Double {
    let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
    return kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
}

var args = Array(CommandLine.arguments.dropFirst())
guard let verb = args.first else { usage("a verb is needed") }
if verb == "--help" || verb == "-h" { say(help); exit(0) }
args.removeFirst()
var opt: [String: String] = [:], rest: [String] = []
var i = 0
while i < args.count {
    if args[i].hasPrefix("--") {
        guard i + 1 < args.count else { usage("\(args[i]) needs a value") }
        opt[String(args[i].dropFirst(2))] = args[i + 1]; i += 2
    } else { rest.append(args[i]); i += 1 }
}
func number(_ k: String, _ d: Double) -> Double {
    guard let s = opt[k] else { return d }
    guard let v = Double(s) else { usage("--\(k) is not a number: \(s)") }
    return v
}
func point(_ k: String) -> CGPoint {
    guard let s = opt[k] else { usage("--\(k) X,Y is needed") }
    let p = s.split(separator: ",").compactMap { Double($0) }
    guard p.count == 2 else { usage("--\(k) is not X,Y: \(s)") }
    return CGPoint(x: p[0], y: p[1])
}
func owner() -> String { guard let o = opt["owner"] else { usage("--owner APP is needed") }; return o }

func ready() {
    let quiet = number("quiet", 2), end = Date(timeIntervalSinceNow: number("wait", 60))
    while personIdle() < quiet {
        if Date() > end { refuse("a person is using the mouse or keyboard (last input \(String(format: "%.1f", personIdle())) s ago)") }
        usleep(200_000)
    }
    let h = held()
    if !h.isEmpty { refuse("held right now: \(h.joined(separator: ", "))") }
}
// The Dock and the window server keep see-through windows over the whole screen.
func top(at p: CGPoint, _ name: String) -> Win {
    guard let w = windows().first(where: { !["Dock", "Window Server"].contains($0.owner) && $0.box.contains(p) }) else { refuse("no window is at \(Int(p.x)),\(Int(p.y))") }
    if w.owner != name { refuse("the topmost window at \(Int(p.x)),\(Int(p.y)) belongs to \(w.owner), not \(name)") }
    if let n = opt["window"], n != String(w.number) { refuse("the topmost window at \(Int(p.x)),\(Int(p.y)) is number \(w.number), not \(n)") }
    return w
}
func mouse(_ t: CGEventType, _ p: CGPoint) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p,
                    mouseButton: t == .rightMouseDown || t == .rightMouseUp ? .right : .left)
    e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: t == .mouseMoved ? 0 : 1); e?.post(tap: .cgSessionEventTap)
}
func bringForward(_ w: Win) {
    // A first click into a window that is not in front only raises it in some apps.
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid_t(w.pid) {
        NSRunningApplication(processIdentifier: pid_t(w.pid))?.activate(options: [])
        usleep(500_000)
    }
}

switch verb {
case "state":
    say("front: \(front()?.localizedName ?? "unknown")")
    say("held: \(held().isEmpty ? "none" : held().joined(separator: ", "))")
    say("person: last input \(String(format: "%.1f", personIdle())) s ago")
    for w in windows() where w.layer == 0 {
        say("window \(w.number)  \(w.owner)  pid \(w.pid)  \(Int(w.box.minX)),\(Int(w.box.minY)) \(Int(w.box.width))x\(Int(w.box.height))")
    }
case "click":
    let p = point("at"), name = owner()
    _ = top(at: p, name); ready(); bringForward(top(at: p, name))
    let w = top(at: p, name)
    mouse(.mouseMoved, p); usleep(60_000)
    let right = opt["button"] == "right"
    mouse(right ? .rightMouseDown : .leftMouseDown, p); usleep(60_000); mouse(right ? .rightMouseUp : .leftMouseUp, p)
    say("clicked \(Int(p.x)),\(Int(p.y)) in \(w.owner) window \(w.number)")
case "drag":
    let a = point("from"), b = point("to"), name = owner()
    _ = top(at: a, name); ready(); bringForward(top(at: a, name))
    let w = top(at: a, name)
    mouse(.mouseMoved, a); usleep(150_000); mouse(.leftMouseDown, a); usleep(120_000)
    for s in 1...20 {
        let t = CGFloat(s) / 20
        mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)); usleep(20_000)
    }
    usleep(100_000); mouse(.leftMouseUp, b)
    say("dragged in \(w.owner) window \(w.number)")
case "type", "key":
    let name = owner()
    var codes: [(CGKeyCode, String)] = []
    if verb == "key" {
        let known: [String: CGKeyCode] = ["return": 36, "tab": 48, "escape": 53, "delete": 51]
        guard let k = rest.first, let c = known[k] else { usage("a key is one of return, tab, escape, delete") }
        codes = [(c, "")]
    } else {
        guard let f = opt["file"], let s = try? String(contentsOfFile: f, encoding: .utf8) else { usage("--file is missing or unreadable") }
        let line = s.hasSuffix("\n") ? String(s.dropLast()) : s
        if line.contains("\n") { usage("the file has more than one line; a line break would send the message early") }
        codes = line.map { (0, String($0)) }
    }
    ready()
    func check() {
        let f = front()?.localizedName ?? "nothing"
        if f != name { refuse("\(f) is in front, not \(name)") }
        if !held().isEmpty { refuse("held right now: \(held().joined(separator: ", "))") }
    }
    check()
    for (n, (c, s)) in codes.enumerated() {
        if n % 10 == 9 { check() }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: c, keyDown: down)
            e?.flags = []
            if !s.isEmpty { let u = Array(s.utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e?.post(tap: .cgSessionEventTap); usleep(6_000)
        }
    }
    say(verb == "key" ? "pressed \(rest[0]) in \(name)" : "typed \(codes.count) characters in \(name)")
default: usage("no such verb: \(verb)")
}
