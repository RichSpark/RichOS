// glance-scroll-fixture.swift — the source app and the input helper for glance-scroll-walk.sh. It is
// built on the host into "Scroll Fixture.app" (app.richos.test.capturepattern) and runs in the guest.
//
//   CaptureProbe page sticky|inset|opaque|grid    open the chosen WebKit test page
//   CaptureProbe front | app-pid ID     the frontmost app's bundle ID | an app's process ID (0 when none)
//   CaptureProbe place ID X Y W H | webarea ID    move and size an app's front window | its page's rectangle
//   CaptureProbe move|down|up X Y       a mouse event at a display point
//   CaptureProbe scroll X Y DY DX       one pixel scroll-wheel event at a display point
//   CaptureProbe press TITLE            press a control of the frontmost app by its accessible name
//   CaptureProbe selection              RichGlance's region selection value ("Crop 576 × 362 px")
//   CaptureProbe glance-has|glance-press|glance-center TITLE    find | press | locate a RichGlance control
//   CaptureProbe glance-observe|glance-observe-window TITLE...    matched title or verified absence
//   CaptureProbe glance-value TITLE     a control's accessibility value in RichGlance's focused window
//   CaptureProbe glance-frame TITLE     that control's frame on screen: x y width height in points
//   CaptureProbe clipboard-size | clipboard-write PATH    the PNG on the pasteboard
import AppKit
import ApplicationServices
import ImageIO
import WebKit

func require(_ ok: Bool, _ reason: String) {
    if !ok { FileHandle.standardError.write(Data((reason + "\n").utf8)); exit(1) }
}

func attr(_ element: AXUIElement, _ name: String, observing: Bool = false) -> CFTypeRef? {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    if observing && status != .noValue && status != .attributeUnsupported {
        require(status == .success, "could not read \(name): AX error \(status.rawValue)")
    }
    return status == .success ? value : nil
}

func cast(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func find(_ root: AXUIElement, _ name: String) -> AXUIElement? {
    find(root, names: [name], observing: false)?.element
}

func find(_ root: AXUIElement, names: Set<String>, observing: Bool) -> (element: AXUIElement, name: String)? {
    var queue = [root]
    var seen = Set<CFHashCode>()
    while !queue.isEmpty, seen.count < 2000 {
        let node = queue.removeFirst()
        guard seen.insert(CFHash(node)).inserted else { continue }
        for key in ["AXTitle", "AXDescription", "AXValue"] {
            if let title = attr(node, key, observing: observing) as? String, names.contains(title) {
                return (node, title)
            }
        }
        if let children = attr(node, "AXChildren", observing: observing) {
            let elements = children as? [AXUIElement]
            if observing { require(elements != nil, "unreadable AXChildren") }
            queue += elements ?? []
        }
    }
    if observing { require(queue.isEmpty, "could not finish reading the accessibility tree") }
    return nil
}

/// A real web page: a translucent sticky site header (80% opaque) over 1820 px of lines of dark
/// blocks the size of words, a red end block, and a white bar fixed to the bottom of the view: dark
/// labels and one green square between blank margins, as an ordinary cookie notice. Every block sits
/// on whole pixels at a place glance-scroll-check.swift works out again from the same numbers, so the
/// saved PNG can be checked pixel by pixel. Keep the two in step. With `inset` the bar stops 70 px
/// short of each side, and the page scrolls past beside it.
func stickyPage(inset: Bool, opaque: Bool) -> String { """
<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;background:#fff;font:15px/22px Helvetica,Arial,sans-serif;color:#1a1a1a}
header{position:sticky;top:0;z-index:2;height:56px;background:\(opaque ? "#1b3a6b" : "rgba(27,58,107,0.8)");color:#fff;display:flex;align-items:center;gap:28px;padding:0 18px;font-weight:bold}
main{position:relative;height:1820px}
main i{position:absolute;height:12px;background:#1a1a1a}
#end{height:50px;background:#b0302a}
#spacer{height:64px}
footer{position:fixed;left:\(inset ? 70 : 0)px;right:\(inset ? 70 : 0)px;bottom:0;z-index:2;height:48px;background:#fff;display:flex;align-items:center;gap:24px;padding:0 18px 0 52px}
footer b{position:absolute;left:30px;top:18px;width:12px;height:12px;background:#2e7d4f}
</style></head><body>
<header><span>Home</span><span>Products</span><span>Pricing</span><span>Docs</span></header>
<main id="text"></main><div id="end"></div><div id="spacer"></div>
<footer><b></b><span>Cookie settings</span><span>Accept</span></footer>
<script>
let s=7;const r=n=>{s=s*48271%2147483647;return s%n};
const main=document.getElementById("text");let y=10;
for(let k=0;y+12<=1810;k++){const last=k%6==5;const end=last?150+r(300):572;let x=22;
for(;;){const w=18+r(70);if(x+w>end)break;const i=document.createElement("i");i.style.cssText="left:"+x+"px;top:"+y+"px;width:"+w+"px";main.appendChild(i);x+=w+8;}
y+=last?34:22;}
</script></body></html>
""" }

// This page has no fixed controls. Integer-aligned tiles and one-pixel separators make misplaced frames
// visible even when the offset is only one pixel. The independent PNG checker recomputes the grid.
func gridPage() -> String { """
<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;background:white}
::-webkit-scrollbar{display:none}
#grid{display:grid;grid-template-columns:repeat(12,95px);grid-auto-rows:55px;width:1140px;height:660px}
#grid i{border-right:1px solid white;border-bottom:1px solid white}
</style></head><body><div id="grid"></div><script>
const grid=document.getElementById("grid");
for(let y=0;y<12;y++)for(let x=0;x<12;x++){
    const tile=document.createElement("i");
    tile.style.background=`rgb(${30+((x*19+y*31)%190)},${30+((x*73+y*17)%190)},${30+((x*7+y*61)%190)})`;
    grid.appendChild(tile);
}
</script></body></html>
""" }

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "page":
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    // On the guest's 1680 × 1050 display the page spans y = 150...528, so the selection the walk
    // drags (y = 162...524) starts inside the sticky header and ends inside the bottom bar.
    let window = NSWindow(contentRect: CGRect(x: 180, y: 522, width: 620, height: 378),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Scrolling Capture Fixture"
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 620, height: 378))
    let page = args.dropFirst().first
    let html = page == "grid" ? gridPage() : stickyPage(inset: page == "inset", opaque: page == "opaque")
    web.loadHTMLString(html, baseURL: nil)
    window.contentView = web
    window.makeKeyAndOrderFront(nil)
    if #available(macOS 14.0, *) { app.activate() } else { app.activate(ignoringOtherApps: true) }
    withExtendedLifetime(window) { app.run() }
case "drag":
    let start = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
    let end = CGPoint(x: Double(args[3])!, y: Double(args[4])!)
    func post(_ type: CGEventType, at point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.post(tap: .cghidEventTap)
    }
    CGWarpMouseCursorPosition(start)
    post(.leftMouseDown, at: start)
    for step in 1...16 {
        Thread.sleep(forTimeInterval: 0.02)
        let fraction = CGFloat(step) / 16
        post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * fraction,
                                           y: start.y + (end.y - start.y) * fraction))
    }
    post(.leftMouseUp, at: end)
case "approve-capture-reminder":
    // macOS can put the reminder over the source while the source still owns the frontmost app.
    // In this disposable VM only, acknowledge RichGlance's reminder by its actual button.
    let centers = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.UserNotificationCenter")
    let allowed = centers.contains { center in
        let root = AXUIElementCreateApplication(center.processIdentifier)
        return find(root, "Allow").map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
    }
    print(allowed ? "yes" : "no")
case "scroll":
    let point = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                        wheel1: Int32(args[3])!, wheel2: Int32(args[4])!, wheel3: 0)!
    CGWarpMouseCursorPosition(point)
    event.location = point
    event.post(tap: .cghidEventTap)
case "glance-press", "glance-has", "glance-center":
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "app.richos.richglance").first else { exit(2) }
    let element = find(AXUIElementCreateApplication(app.processIdentifier), args[1])
    if args[0] == "glance-has" { print(element == nil ? "no" : "yes") }
    else if args[0] == "glance-center" {
        // Where a hand clicks the control: the center of its frame, in display points.
        guard let element, let position = attr(element, "AXPosition"), let extent = attr(element, "AXSize") else { exit(2) }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
        print("\(Int(point.x + size.width / 2)),\(Int(point.y + size.height / 2))")
    }
    else { require(element.map { AXUIElementPerformAction($0, kAXPressAction as CFString) } == .success, "control unavailable: \(args[1])") }
case "glance-observe", "glance-observe-window":
    let names = Set(args.dropFirst())
    require(!names.isEmpty, "supply at least one control title")
    let focusedWindowOnly = args[0] == "glance-observe-window"
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "app.richos.richglance")
    if focusedWindowOnly { require(!apps.isEmpty, "RichGlance is not running") }
    for app in apps {
        require(AXIsProcessTrusted(), "accessibility access is unavailable")
        var root = AXUIElementCreateApplication(app.processIdentifier)
        if focusedWindowOnly {
            // The Window menu is outside the focused capture panel.
            guard let window = cast(attr(root, "AXFocusedWindow", observing: true)) else {
                FileHandle.standardError.write(Data("could not observe the focused RichGlance window\n".utf8))
                exit(1)
            }
            root = window
        }
        if let match = find(root, names: names, observing: true) {
            print(match.name)
            exit(0)
        }
    }
    // A query that completed without the control, including when RichGlance has exited.
    print("absent")
case "glance-value":
    // Inside the focused window (the overlay), so the menu bar's Window menu is not read for Window.
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "app.richos.richglance").first,
          let window = cast(attr(AXUIElementCreateApplication(app.processIdentifier), "AXFocusedWindow")),
          let element = find(window, args[1]) else { exit(2) }
    let value = attr(element, "AXValue")
    print((value as? NSNumber)?.stringValue ?? (value as? String) ?? "")
case "glance-frame":
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "app.richos.richglance").first,
          let window = cast(attr(AXUIElementCreateApplication(app.processIdentifier), "AXFocusedWindow")),
          let element = find(window, args[1]),
          let position = attr(element, "AXPosition"), let size = attr(element, "AXSize") else { exit(2) }
    var origin = CGPoint.zero, extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &origin)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    print("\(Int(origin.x)) \(Int(origin.y)) \(Int(extent.width.rounded(.up))) \(Int(extent.height.rounded(.up)))")
case "clipboard-size":
    guard let data = NSPasteboard.general.data(forType: .png),
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { exit(2) }
    print("\(image.width) × \(image.height) px")
case "clipboard-write":
    guard let data = NSPasteboard.general.data(forType: .png) else { exit(2) }
    try data.write(to: URL(fileURLWithPath: args[1]))
case "place", "webarea":
    // A browser's front window moved and sized (place ID X Y W H), or the display rectangle of the page
    // it shows (webarea ID, printed as X Y W H in points), for glance-browser-scroll-walk.sh.
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: args[1]).first else { exit(2) }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    guard let window = cast(attr(root, "AXFocusedWindow")) ?? (attr(root, "AXWindows") as? [AXUIElement])?.first else { exit(2) }
    if args[0] == "place" {
        var origin = CGPoint(x: Double(args[2])!, y: Double(args[3])!)
        var size = CGSize(width: Double(args[4])!, height: Double(args[5])!)
        require(AXUIElementSetAttributeValue(window, "AXPosition" as CFString, AXValueCreate(.cgPoint, &origin)!) == .success
            && AXUIElementSetAttributeValue(window, "AXSize" as CFString, AXValueCreate(.cgSize, &size)!) == .success,
                "could not place the window")
        break
    }
    func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attr(element, "AXPosition"), let extent = attr(element, "AXSize") else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
    // Chrome builds its page's accessibility tree only for a client that asks for it.
    AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    var web: AXUIElement?
    for _ in 0..<20 where web == nil {
        var queue = [window]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if attr(node, "AXRole") as? String == "AXWebArea" { web = node; break }
            queue += attr(node, "AXChildren") as? [AXUIElement] ?? []
        }
        if web == nil { Thread.sleep(forTimeInterval: 0.25) }
    }
    // Safari's web area is the whole document; the part on screen is its scroll area, inside the window.
    guard let web, var rect = frame(web), let bounds = frame(window) else { exit(2) }
    if let parent = cast(attr(web, "AXParent")), attr(parent, "AXRole") as? String == "AXScrollArea",
       let visible = frame(parent) { rect = visible }
    rect = rect.intersection(bounds)
    print("\(Int(rect.minX)) \(Int(rect.minY)) \(Int(rect.width)) \(Int(rect.height))")
case "app-pid":
    print(NSRunningApplication.runningApplications(withBundleIdentifier: args[1]).first?.processIdentifier ?? 0)
case "front":
    print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
case "move", "down", "up":
    let point = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
    let type: CGEventType = args[0] == "move" ? .mouseMoved : args[0] == "down" ? .leftMouseDown : .leftMouseUp
    if type == .mouseMoved { CGWarpMouseCursorPosition(point) }
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!.post(tap: .cghidEventTap)
case "press":
    let app = AXUIElementCreateApplication(NSWorkspace.shared.frontmostApplication!.processIdentifier)
    require(find(app, args[1]).map { AXUIElementPerformAction($0, kAXPressAction as CFString) } == .success, "action unavailable")
case "selection":
    let app = AXUIElementCreateApplication(NSWorkspace.shared.frontmostApplication!.processIdentifier)
    guard let window = cast(attr(app, "AXFocusedWindow")), let selector = find(window, "Region selection") else { exit(2) }
    print(attr(selector, "AXValue") as? String ?? "")
default:
    exit(2)
}
