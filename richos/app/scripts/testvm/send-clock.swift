// send-clock — how long after Return does an app put up its next panel?
//
// Run IN THE GUEST, compiled on the host (swiftc -O send-clock.swift -o send-clock), with the
// message already typed and the caret in the box:
//
//   send-clock PID [MIN_WIDTH [TIMEOUT_SECONDS]]
//
// It presses Return at the HID event tap, where a real keyboard's events enter, and reads the
// window list every 10 ms on the guest's own clock. The panel is the first on-screen window of
// PID above the ordinary window layer, at least MIN_WIDTH points wide (default 500), that was not
// there before. Two JSON lines, flushed as they happen:
//   {"sent_ms": EPOCH_MS}
//   {"panel_ms": EPOCH_MS, "after_ms": N, "window": [x, y, w, h]}
// TIMEOUT_SECONDS 0 only presses Return. Exit 1 when no panel appears in time (default 60 s), 2 on
// bad arguments, outside a virtual machine or without the permission to post events. Written for
// the card "Let Rich use your Mac for this job?" (computer-card-walk.py).
import AppKit

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data(("send-clock: " + message + "\n").utf8))
    exit(code)
}

let arguments = CommandLine.arguments
guard (2...4).contains(arguments.count), let pid = Int32(arguments[1]),
      let width = arguments.count > 2 ? Double(arguments[2]) : 500,
      let timeout = arguments.count > 3 ? Double(arguments[3]) : 60, width >= 0, timeout >= 0 else {
    fail(2, "usage: send-clock PID [MIN_WIDTH [TIMEOUT_SECONDS]]")
}
var vm: Int32 = 0
var size = MemoryLayout<Int32>.size
// Never on the operator's Mac: Return would go to whatever he is writing.
guard sysctlbyname("kern.hv_vmm_present", &vm, &size, nil, 0) == 0, vm == 1 else {
    fail(2, "refusing to press a key outside a virtual machine")
}
guard CGPreflightPostEventAccess() else { fail(2, "this process may not post events") }

func panels() -> [Int: CGRect] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var found: [Int: CGRect] = [:]
    for row in list where (row[kCGWindowOwnerPID as String] as? Int32) == pid {
        guard let layer = row[kCGWindowLayer as String] as? Int, layer > 0,
              let number = row[kCGWindowNumber as String] as? Int,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= width else { continue }
        found[number] = rect
    }
    return found
}
func say(_ row: [String: Any]) {
    print(String(data: try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
    fflush(stdout)
}
func now() -> Int { Int((Date().timeIntervalSince1970 * 1000).rounded()) }

let before = Set(panels().keys)
let sent = now()
for down in [true, false] {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down) else { fail(2, "no keyboard event") }
    event.post(tap: .cghidEventTap)
    usleep(20_000)
}
say(["sent_ms": sent])
if timeout == 0 { exit(0) }
while Double(now() - sent) < timeout * 1000 {
    if let (_, box) = panels().first(where: { !before.contains($0.key) }) {
        let shown = now()
        say(["panel_ms": shown, "after_ms": shown - sent,
             "window": [box.minX, box.minY, box.width, box.height].map { Int($0.rounded()) }])
        exit(0)
    }
    usleep(10_000)
}
fail(1, "no new panel of pid \(pid) within \(timeout) s")
