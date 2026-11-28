// hover-delay — how long after the pointer settles does an app show a hover window (a tooltip)?
//
// Run IN THE GUEST, compiled on the host (swiftc -O hover-delay.swift -o hover-delay), started
// over guest.sh BEFORE the walk moves the real mouse (pointer-drag.sh --hover):
//
//   hover-delay PID X,Y [TIMEOUT_SECONDS]
//
// It reads the pointer and the window list on the guest's own clock every 2 ms. The pointer has
// settled when it is within 3 points of X,Y (top-left screen coordinates, as ax.sh reports them);
// its last move is the settle instant. The answer is the time from that instant to the first
// on-screen window of PID that was not on screen before the pointer arrived. One JSON line:
//   {"settled_to_shown_ms": N, "window": [x, y, w, h], "arrived_after_ms": N}
// Exit 1 with a sentence when the pointer never arrives or no new window appears in time; exit 2
// on bad arguments. It never posts input and needs no permission: window bounds and the pointer
// are readable without Screen Recording. Written for RichFiles' toolbar tooltips, which appear
// about 350 ms after the pointer settles.
import AppKit

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data(("hover-delay: " + message + "\n").utf8))
    exit(code)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4, let pid = Int32(arguments[1]) else {
    fail(2, "usage: hover-delay PID X,Y [TIMEOUT_SECONDS]")
}
let point = arguments[2].split(separator: ",").compactMap { Double($0) }
guard point.count == 2, point.allSatisfy(\.isFinite) else { fail(2, "X,Y must be two numbers") }
let timeout = arguments.count == 4 ? (Double(arguments[3]) ?? -1) : 8
guard timeout > 0 else { fail(2, "TIMEOUT_SECONDS must be a positive number") }

func windows() -> [Int: CGRect] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var found: [Int: CGRect] = [:]
    for row in list where (row[kCGWindowOwnerPID as String] as? Int32) == pid {
        guard let number = row[kCGWindowNumber as String] as? Int,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
        found[number] = rect
    }
    return found
}

func pointer() -> CGPoint? { CGEvent(source: nil)?.location }

let started = DispatchTime.now().uptimeNanoseconds
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000 }

var baseline = Set(windows().keys)
var last = pointer()
var lastMove = now()
var arrived: Double?
while now() < timeout * 1000 {
    let location = pointer()
    if let location, location != last {
        last = location
        lastMove = now()
    }
    let current = windows()
    // A window that went away is forgotten, so the same panel shown again counts as new.
    baseline.formIntersection(current.keys)
    let new = current.filter { !baseline.contains($0.key) }
    if let location, abs(location.x - point[0]) <= 3, abs(location.y - point[1]) <= 3 {
        if arrived == nil { arrived = now() }
        if let (_, rect) = new.first {
            let shown = now()
            let row: [String: Any] = [
                "settled_to_shown_ms": Int((shown - lastMove).rounded()),
                "window": [rect.minX, rect.minY, rect.width, rect.height].map { Int($0.rounded()) },
                "arrived_after_ms": Int((arrived ?? shown).rounded()),
            ]
            let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            print(String(data: data, encoding: .utf8)!)
            exit(0)
        }
    } else {
        // A window shown before the pointer arrived is not the answer.
        baseline = Set(current.keys)
    }
    usleep(2000)
}
fail(1, arrived == nil ? "the pointer never reached \(arguments[2]) within \(timeout) s"
                       : "no new window of pid \(pid) appeared within \(timeout) s of the pointer arriving")
