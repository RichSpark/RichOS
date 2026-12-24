// desk.swift: inspect the windows, then target one by owner AND number.
// Build once with swiftc -O desk.swift -o <scratch>/desk.
#if !DESK_FIXTURE
import AppKit
import ApplicationServices
#endif
import CoreGraphics
import Foundation

let help = """
desk state                                           front app, held modifiers, idle time and windows
desk click --owner APP --window N --at X,Y           click in this window
desk drag  --owner APP --window N --from X,Y --to X,Y
desk type  --owner APP --window N --file FILE        type one line while this window has focus
desk key   --owner APP --window N return|tab|escape|delete

options: --quiet S   a person's input must be at least S seconds old (default 2)
         --wait S    wait up to S seconds for that (default 60)
         --button right   click with the right button (a tab's own menu)
exit 0 done, 2 usage, 3 refused or stopped (earlier input may have been sent)
"""

func say(_ s: String) { print(s) }
func refuse(_ s: String) -> Never { FileHandle.standardError.write(Data(("desk: refused, " + s + "\n").utf8)); exit(3) }
func usage(_ s: String) -> Never { FileHandle.standardError.write(Data(("desk: " + s + "\n" + help + "\n").utf8)); exit(2) }

struct Win { let number: Int, owner: String, pid: Int, layer: Int, box: CGRect }
#if !DESK_FIXTURE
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
func front() -> String? {
    NSWorkspace.shared.frontmostApplication?.localizedName
}

// A floating panel or a second browser window can share the app's PID and
// even its bounds. Match the actual focused AX window to the WindowServer ID.
// This macOS bridge is private. If unavailable, never guess from the z-order.
func focusedWindow(pid: Int) -> Int? {
    let app = AXUIElementCreateApplication(pid_t(pid))
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFrontmostAttribute as CFString, &value) == .success,
          value as? Bool == true,
          AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
          let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
    typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    var id: CGWindowID = 0
    guard unsafeBitCast(symbol, to: WindowNumber.self)(value as! AXUIElement, &id) == .success else { return nil }
    return Int(id)
}
func held() -> [String] {
    let f = CGEventSource.flagsState(.combinedSessionState)
    let all: [(CGEventFlags, String)] = [(.maskCommand, "Command"), (.maskShift, "Shift"), (.maskAlternate, "Option"),
                                         (.maskControl, "Control"), (.maskSecondaryFn, "Globe")]
    return all.filter { f.contains($0.0) }.map { $0.1 }
}
// Session-tap posts do not count as physical input.
let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                            .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
                            .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
func personIdle() -> Double {
    kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
}
func inputCounts() -> [UInt32] {
    kinds.map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
}
func buttonHeld() -> Bool {
    [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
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

func key(_ code: CGKeyCode, _ text: String, down: Bool) {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        refuse("could not create a keyboard event")
    }
    event.flags = []
    if !text.isEmpty {
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    event.post(tap: .cgSessionEventTap)
}
#endif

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
    guard let v = Double(s), v.isFinite, v >= 0 else { usage("--\(k) is not a number: \(s)") }
    return v
}
func point(_ k: String) -> CGPoint {
    guard let s = opt[k] else { usage("--\(k) X,Y is needed") }
    let p = s.split(separator: ",").compactMap { Double($0) }
    guard p.count == 2 else { usage("--\(k) is not X,Y: \(s)") }
    return CGPoint(x: p[0], y: p[1])
}
func owner() -> String { guard let o = opt["owner"] else { usage("--owner APP is needed") }; return o }

func windowNumber() -> Int {
    guard let raw = opt["window"], let number = UInt32(raw), number > 0 else { usage("--window N is needed") }
    return Int(number)
}

// Wait only before starting. A new hardware event ends this command even
// when a slow focus query outlasts --quiet or the caller chose --quiet 0.
func ready() -> [UInt32] {
    let quiet = number("quiet", 2), end = Date(timeIntervalSinceNow: number("wait", 60))
    while true {
        let counts = inputCounts()
        if personIdle() >= quiet && !buttonHeld() {
            if !held().isEmpty { refuse("a modifier is held") }
            return counts
        }
        if Date() >= end { refuse("a person is using the mouse or keyboard") }
        usleep(200_000)
    }
}
func interrupted(_ counts: [UInt32]) -> Bool {
    buttonHeld() || !held().isEmpty || personIdle() < number("quiet", 2) || inputCounts() != counts
}

// Menus and panels have their own numbers above layer zero. List exactly
// the windows we can target, excluding the full-screen system overlays.
func targets() -> [Win] {
    windows().filter { !["Dock", "Window Server"].contains($0.owner) }
}
func top(at point: CGPoint) -> Win? {
    targets().first { $0.box.contains(point) }
}
func target(at point: CGPoint, name: String, number: Int) -> Win {
    guard let w = top(at: point) else { refuse("no window is at the point") }
    guard w.owner == name, w.number == number else { refuse("the topmost window is \(w.owner) window \(w.number)") }
    return w
}

switch verb {
case "state":
    say("front: \(front() ?? "unknown")")
    say("held: \(held().isEmpty ? "none" : held().joined(separator: ", "))")
    say("person: last input \(String(format: "%.1f", personIdle())) s ago")
    for w in targets() {
        say("window \(w.number)  \(w.owner)  pid \(w.pid)  \(Int(w.box.minX)),\(Int(w.box.minY)) \(Int(w.box.width))x\(Int(w.box.height))")
    }
case "click", "drag":
    let name = owner(), number = windowNumber()
    let drag = verb == "drag", right = !drag && opt["button"] == "right"
    let a = point(drag ? "from" : "at"), b = drag ? point("to") : a
    let w = target(at: a, name: name, number: number)
    let counts = ready()
    func checkPointer() {
        guard target(at: a, name: name, number: number).pid == w.pid, !interrupted(counts) else {
            refuse("the window or the person's input changed")
        }
    }
    checkPointer()
    bringForward(w)
    checkPointer()
    mouse(.mouseMoved, a)
    usleep(drag ? 150_000 : 60_000)
    checkPointer()
    mouse(right ? .rightMouseDown : .leftMouseDown, a)
    usleep(drag ? 120_000 : 60_000)
    if drag {
        var previous = a
        for step in 1...20 {
            let t = CGFloat(step) / 20
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            // Mouse-down established the drag target. The next point can
            // be outside its current bounds when moving or resizing it.
            guard targets().contains(where: { $0.number == number && $0.pid == w.pid && $0.owner == name }),
                  !interrupted(counts) else {
                mouse(.leftMouseUp, previous)
                refuse("drag stopped because the window or the person's input changed")
            }
            mouse(.leftMouseDragged, p)
            previous = p
            usleep(20_000)
        }
    }
    mouse(right ? .rightMouseUp : .leftMouseUp, b)
    say("\(drag ? "dragged" : "clicked") in \(name) window \(number)")
case "type", "key":
    let name = owner(), number = windowNumber()
    var codes: [(CGKeyCode, String)] = []
    if verb == "key" {
        let known: [String: CGKeyCode] = ["return": 36, "tab": 48, "escape": 53, "delete": 51]
        guard let k = rest.first, let c = known[k] else { usage("a key is one of return, tab, escape, delete") }
        codes = [(c, "")]
    } else {
        guard let f = opt["file"], let s = try? String(contentsOfFile: f, encoding: .utf8) else { usage("--file is missing or unreadable") }
        let line = s.last == "\n" ? String(s.dropLast()) : s
        if line.contains(where: \.isNewline) { usage("the file has more than one line or a line break") }
        codes = line.map { (0, String($0)) }
    }
    let counts = ready()
    for (code, text) in codes {
        guard let w = windows().first(where: { $0.number == number && $0.owner == name }),
              focusedWindow(pid: w.pid) == number else { refuse("\(name) window \(number) does not have focus") }
        guard !interrupted(counts) else { refuse("a person resumed using the mouse or keyboard") }
        key(code, text, down: true)
        usleep(6_000)
        // Always release our own press, including when the person takes over.
        key(code, text, down: false)
        usleep(6_000)
    }
    say(verb == "key" ? "pressed \(rest[0]) in \(name)" : "typed \(codes.count) characters in \(name)")
default: usage("no such verb: \(verb)")
}
