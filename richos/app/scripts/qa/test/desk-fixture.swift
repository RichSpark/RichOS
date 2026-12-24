// Test doubles for desk.swift. No AppKit, window queries or event posting.
#if !DESK_FIXTURE
#error("Only compile with the offline desk command")
#endif
import CoreGraphics
import Foundation

private let scenario = ProcessInfo.processInfo.environment["DESK_CASE"]
private var moved = false
private var pressed = false
private var keys = 0
private var drags = 0
private var originY: CGFloat = 0

func windows() -> [Win] {
    let swap = scenario == "other" || (scenario == "after-move" && moved)
    var list = (swap ? [42, 41] : [41, 42]).map {
        Win(number: $0, owner: "Example", pid: 7, layer: 0, box: CGRect(x: 0, y: originY, width: 500, height: 300))
    }
    if scenario == "menu" {
        list.insert(Win(number: 77, owner: "Example", pid: 7, layer: 101,
                        box: CGRect(x: 10, y: 10, width: 90, height: 70)), at: 0)
    }
    if scenario == "closed" && drags > 0 { list.removeFirst() }
    return list
}
func front() -> String? { "Example" }
func focusedWindow(pid: Int) -> Int? {
    if scenario == "unknown-focus" { return nil }
    return scenario == "other" || (scenario == "focus-switch" && keys > 0) ? 42 : 41
}
func held() -> [String] { scenario == "modifier" && keys > 0 ? ["Shift"] : [] }
func personIdle() -> Double { scenario == "resumed" && keys > 0 ? 0 : 5 }
func buttonHeld() -> Bool { scenario == "held" }
func inputCounts() -> [UInt32] {
    [(scenario == "input" && keys > 0) || (scenario == "drag-input" && drags > 0) ? 1 : 0]
}
func bringForward(_ w: Win) {}
func mouse(_ action: CGEventType, _ point: CGPoint) {
    switch action {
    case .mouseMoved: moved = true
    case .leftMouseDown, .rightMouseDown: pressed = true
    case .leftMouseDragged:
        drags += 1
        if scenario == "moving" { originY = point.y - 10 }
    case .leftMouseUp, .rightMouseUp: pressed = false
    default: fatalError("unexpected mouse event")
    }
    print("pointer pressed=\(pressed) drags=\(drags)")
}
func key(_ code: CGKeyCode, _ text: String, down: Bool) {
    if down { keys += 1 }
    print("keys=\(keys) down=\(down)")
}
