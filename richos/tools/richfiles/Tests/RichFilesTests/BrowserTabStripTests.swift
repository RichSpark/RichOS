import AppKit
import SwiftUI
import XCTest
@testable import RichFiles
@testable import RichFilesCore

/// The CEO's order of 2026-12-21, as round 162 answers it: with many tabs the + left the window and the last
/// tab was cut through its close button, the wheel did nothing, and tabs could not be dragged into a new order.
@MainActor
final class BrowserTabStripTests: XCTestCase {
    /// His eight tabs and six more, as the round opens them, with each tab's natural width (name, icon,
    /// close button and padding) in points. The widths are inputs, close to what Inter draws at 16 px.
    static let tabs: [(String, CGFloat)] = [
        ("screen-recordings", 209), ("Desktop", 132), ("images", 121), ("video-files", 146), ("2026-12-12_2", 160),
        ("ab", 88), ("RichOS ideas", 168), ("gohighlevel", 158), ("Downloads", 152), ("Q4 board pack", 175),
        ("Invoices 2026", 170), ("Client photos", 172), ("Contracts", 146), ("Podcast edits", 170)
    ]
    /// The strip's width (everything left of Workspaces) in a 1000 px window and in a 1400 px one.
    static let narrow: CGFloat = 760
    static let wide: CGFloat = 1160

    @MainActor
    private struct Strip {
        let layout = BrowserTabStripLayout()
        var ids: [UUID]
        var natural: [UUID: CGFloat]
        var selected: UUID
        var width: CGFloat

        init(count: Int, width: CGFloat, selected index: Int? = nil) {
            ids = (0..<count).map { _ in UUID() }
            natural = Dictionary(uniqueKeysWithValues: zip(ids, BrowserTabStripTests.tabs.prefix(count).map(\.1)))
            selected = ids[index ?? count - 1]
            self.width = width
            update()
        }

        func update() {
            layout.update(order: ids, selected: selected, natural: natural, width: width, metrics: .init())
            layout.settle()
        }

        var frame: BrowserTabStripLayout.Frame { layout.frame }

        func place(_ i: Int) -> BrowserTabStripLayout.TabFrame { frame.tabs[ids[i]]! }
    }

    /// At rest: every drawn tab is whole and inside the strip, and the counts add up to the tabs not drawn.
    private func assertNothingHalfDrawn(_ strip: Strip, file: StaticString = #filePath, line: UInt = #line) {
        let frame = strip.frame
        var drawn = 0
        for (index, id) in strip.ids.enumerated() {
            let place = frame.tabs[id]!
            if place.hidden { continue }
            drawn += 1
            XCTAssertEqual(place.cutLeading, 0, "tab \(index) is cut on the left", file: file, line: line)
            XCTAssertEqual(place.cutTrailing, 0, "tab \(index) is cut on the right", file: file, line: line)
            XCTAssertGreaterThanOrEqual(place.x, -0.5, "tab \(index) starts before the strip", file: file, line: line)
            XCTAssertLessThanOrEqual(place.x + place.width, frame.viewportWidth + 0.5,
                                     "tab \(index) ends past the strip", file: file, line: line)
        }
        if frame.overflow {
            XCTAssertEqual(frame.hiddenLeading + frame.hiddenTrailing + drawn, strip.ids.count, file: file, line: line)
        }
    }

    private func assertSelectedWhollyVisible(_ strip: Strip, file: StaticString = #filePath, line: UInt = #line) {
        let place = strip.frame.tabs[strip.selected]!
        XCTAssertFalse(place.hidden, "the selected tab is not drawn", file: file, line: line)
        XCTAssertEqual(place.visibleWidth, place.width, "the selected tab is cut", file: file, line: line)
        XCTAssertGreaterThanOrEqual(place.x, -0.5, "the selected tab starts before the strip", file: file, line: line)
        XCTAssertLessThanOrEqual(place.x + place.width, strip.frame.viewportWidth + 0.5,
                                 "the selected tab (and its close button) ends past the strip", file: file, line: line)
    }

    func testNewTabButtonStaysInsideTheStripWithManyTabsAtANarrowWidth() {
        var strip = Strip(count: 14, width: Self.narrow)
        XCTAssertTrue(strip.frame.overflow)
        // + is pinned at the strip's end, after the right count, never past it.
        XCTAssertEqual(strip.frame.plusX, Self.narrow - 32)
        XCTAssertEqual(strip.frame.viewportX + strip.frame.viewportWidth + 4 + 48 + 4, strip.frame.plusX)
        assertNothingHalfDrawn(strip)
        assertSelectedWhollyVisible(strip)
        // Another tab (selected, at the end) changes nothing about where + is.
        strip.ids.append(UUID())
        strip.natural[strip.ids.last!] = 150
        strip.selected = strip.ids.last!
        strip.update()
        XCTAssertEqual(strip.frame.plusX, Self.narrow - 32)
        assertSelectedWhollyVisible(strip)
        assertNothingHalfDrawn(strip)
    }

    func testWhileTheTabsFitPlusSitsRightAfterTheLastTab() {
        let strip = Strip(count: 3, width: Self.wide)
        XCTAssertFalse(strip.frame.overflow)
        let last = strip.place(2)
        XCTAssertEqual(strip.frame.plusX, last.x + last.width + 4)
        XCTAssertEqual(strip.place(0).width, 210, "a tab keeps its name's width (plus 1, as the round measures)")
    }

    /// Found with the empty List columns of 2026-12-27: while the tabs fit, the strip never came to rest, so an
    /// idle window redrew 60 times a second and kept a whole core busy.
    func testTheStripComesToRest() {
        for count in [1, 2, 14] {
            let strip = Strip(count: count, width: Self.narrow, selected: 0)
            XCTAssertEqual(strip.frame.overflow, count == 14)
            var frames = 0
            while strip.layout.step(milliseconds: 16), frames < 600 { frames += 1 }
            XCTAssertLessThan(frames, 600, "\(count) tabs: still moving after 600 frames")
        }
    }

    func testHisEightTabsAtHisWidthShowTheSelectedTabWhole() {
        // His screenshot: "gohighlevel", the last of eight, selected and cut through its name and close button.
        let strip = Strip(count: 8, width: Self.wide - 60)
        XCTAssertTrue(strip.frame.overflow)
        assertSelectedWhollyVisible(strip)
        assertNothingHalfDrawn(strip)
        XCTAssertGreaterThan(strip.frame.hiddenLeading, 0, "the tabs before it are counted at the left end")
        XCTAssertEqual(strip.frame.hiddenTrailing, 0)
    }

    func testOneWheelNotchMovesOneWholeTabAndTheSelectedTabIsHeldAtTheEnd() {
        let strip = Strip(count: 14, width: Self.narrow, selected: 2)
        XCTAssertEqual(strip.layout.target, 0)
        let stops = strip.layout.stops
        XCTAssertGreaterThan(stops.count, 3)
        // Toward the last tab, one notch at a time: each notch is one rest position.
        for notch in 1...(stops.count + 2) {
            strip.layout.wheel(dx: 0, dy: 1, precise: false)
            XCTAssertEqual(strip.layout.target, stops[min(notch, stops.count - 1)], "notch \(notch)")
            strip.layout.settle()
            assertSelectedWhollyVisible(strip)
            assertNothingHalfDrawn(strip)
        }
        // Scrolled past, the selected tab is held at the left end, whole, with its edge line.
        XCTAssertEqual(strip.place(2).held, .leading)
        XCTAssertEqual(strip.place(2).x, 0)
        XCTAssertEqual(strip.frame.hiddenTrailing, 0, "at the last rest position every remaining tab fits")
        // And back: up or left goes toward the first tab, and it is set down in its own place.
        for _ in stops { strip.layout.wheel(dx: 0, dy: -1, precise: false) }
        strip.layout.settle()
        XCTAssertEqual(strip.layout.scroll, 0)
        XCTAssertNil(strip.place(2).held)
        assertNothingHalfDrawn(strip)
    }

    func testATrackpadFollowsTheFingersThenSettlesOnAWholeTab() {
        let strip = Strip(count: 14, width: Self.narrow, selected: 0)
        for _ in 0..<9 { strip.layout.wheel(dx: 7.5, dy: 0.4, precise: true) }
        XCTAssertEqual(strip.layout.target, 67.5, accuracy: 0.001, "1:1 while the fingers move")
        strip.layout.step(milliseconds: 16)
        XCTAssertEqual(strip.layout.scroll, 67.5, accuracy: 0.001)
        strip.layout.settleGesture()
        XCTAssertTrue(strip.layout.stops.contains(strip.layout.target))
        XCTAssertGreaterThan(strip.layout.target, 67.5, "onward in the direction of travel")
        strip.layout.settle()
        assertNothingHalfDrawn(strip)
        assertSelectedWhollyVisible(strip)
        // A movement under 14 px goes back where it was.
        let rest = strip.layout.target
        strip.layout.wheel(dx: 10, dy: 0, precise: true)
        strip.layout.settleGesture()
        XCTAssertEqual(strip.layout.target, rest)
        // Past either end there is only a little give, and it springs back.
        for _ in 0..<40 { strip.layout.wheel(dx: -30, dy: 0, precise: true) }
        XCTAssertGreaterThanOrEqual(strip.layout.target, -48)
        strip.layout.settleGesture()
        XCTAssertEqual(strip.layout.target, 0)
    }

    func testCountsBringTheHiddenTabsIntoView() {
        let strip = Strip(count: 14, width: Self.narrow, selected: 0)
        let right = strip.frame.hiddenTrailing
        XCTAssertGreaterThan(right, 0)
        XCTAssertEqual(strip.frame.hiddenLeading, 0)
        strip.layout.page(1)
        strip.layout.settle()
        XCTAssertLessThan(strip.frame.hiddenTrailing, right)
        XCTAssertGreaterThan(strip.frame.hiddenLeading, 0)
        assertNothingHalfDrawn(strip)
        assertSelectedWhollyVisible(strip)
        for _ in 0..<strip.ids.count where strip.frame.hiddenLeading > 0 {
            let before = strip.frame.hiddenLeading
            strip.layout.page(-1)
            strip.layout.settle()
            XCTAssertLessThan(strip.frame.hiddenLeading, before)
        }
        XCTAssertEqual(strip.layout.scroll, 0)
    }

    func testChoosingAHiddenTabBringsItWhollyIntoView() {
        var strip = Strip(count: 14, width: Self.narrow, selected: 0)
        XCTAssertTrue(strip.place(12).hidden)
        strip.selected = strip.ids[12]
        strip.update()
        assertSelectedWhollyVisible(strip)
        assertNothingHalfDrawn(strip)
        // So does a narrower window.
        strip.width = 520
        strip.update()
        assertSelectedWhollyVisible(strip)
        assertNothingHalfDrawn(strip)
    }

    func testNamesKeepTheirWidthUpTo240() {
        let layout = BrowserTabStripLayout()
        XCTAssertEqual(layout.tabWidth(natural: 40), 100)
        XCTAssertEqual(layout.tabWidth(natural: 151.4), 152)
        XCTAssertEqual(layout.tabWidth(natural: 900), 240)
    }

    // MARK: - Dragging

    private func browser(_ names: [String]) throws -> (BrowserModel, URL, () -> Void) {
        let temporary = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let root = URL(fileURLWithPath: temporary, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("RichFilesTabStrip-\(UUID().uuidString)", isDirectory: true)
        for name in names {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name, isDirectory: true),
                                                    withIntermediateDirectories: true)
        }
        let suite = "richfiles-tab-strip-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = BrowserModel(start: root.appendingPathComponent(names[0], isDirectory: true), defaults: defaults)
        for name in names.dropFirst() { model.newTab(root.appendingPathComponent(name, isDirectory: true)) }
        return (model, root, {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        })
    }

    /// The strip wired to a browser the way `BrowserTabStrip` wires it.
    private func wire(_ model: BrowserModel, width: CGFloat) -> BrowserTabStripLayout {
        let layout = BrowserTabStripLayout()
        layout.select = { model.switchTab($0) }
        layout.move = { model.moveTab($0, to: $1) }
        let widths = Dictionary(uniqueKeysWithValues: model.tabs.enumerated().map { ($1.id, Self.tabs[$0].1) })
        layout.update(order: model.tabs.map(\.id), selected: model.currentTabID, natural: widths, width: width, metrics: .init())
        layout.settle()
        return layout
    }

    private func drag(_ layout: BrowserTabStripLayout, _ id: UUID, by distance: CGFloat, cancel: Bool = false) {
        let start = layout.frame.tabs[id]!.x + 30
        layout.pointerDown(on: id, at: start)
        var x = start
        while abs(x - start) < abs(distance) {
            x += min(6, abs(distance) - abs(x - start)) * (distance > 0 ? 1 : -1)
            layout.pointerMoved(to: x)
            layout.step(milliseconds: 16)
        }
        if cancel { layout.cancelDrag() }
        layout.pointerUp()
        layout.settle()
    }

    func testDraggingATabMovesItAndChoosesIt() throws {
        let names = Self.tabs.prefix(4).map(\.0)
        let (model, _, cleanup) = try browser(names)
        defer { cleanup() }
        let layout = wire(model, width: Self.wide)
        let desktop = model.tabs[1].id
        XCTAssertEqual(model.tabs.map(\.title), ["screen-recordings", "Desktop", "images", "video-files"])
        // Desktop dragged right past images and video-files' middles.
        drag(layout, desktop, by: 121 + 4 + 146 + 4)
        XCTAssertEqual(model.tabs.map(\.title), ["screen-recordings", "images", "video-files", "Desktop"])
        XCTAssertEqual(model.currentTabID, desktop, "a tab is chosen on press")
        XCTAssertFalse(layout.isDragging)
        // Its new place is its place: the tabs draw in the new order.
        let places = model.tabs.map { layout.frame.tabs[$0.id]!.x }
        XCTAssertEqual(places, places.sorted())
        // Back to the front.
        drag(layout, desktop, by: -(209 + 121 + 146 + 12))
        XCTAssertEqual(model.tabs.map(\.title), ["Desktop", "screen-recordings", "images", "video-files"])
    }

    func testHoldingADraggedTabNearAnEndScrollsTheStrip() throws {
        let names = Self.tabs.map(\.0)
        let (model, _, cleanup) = try browser(names)
        defer { cleanup() }
        let layout = wire(model, width: Self.narrow)
        // Bring the first tabs into view, then lift "Desktop" and hold it 10 px from the strip's right end.
        for _ in 0..<layout.stops.count { layout.wheel(dx: 0, dy: -1, precise: false) }
        layout.settle()
        let desktop = model.tabs[1].id
        XCTAssertEqual(layout.scroll, 0)
        let start = layout.frame.tabs[desktop]!.x + 30
        layout.pointerDown(on: desktop, at: start)
        layout.pointerMoved(to: start + 8)
        XCTAssertTrue(layout.isDragging)
        let edge = layout.viewport - 10
        var x = start + 8
        while x < edge { x = min(edge, x + 6); layout.pointerMoved(to: x); layout.step(milliseconds: 16) }
        let before = layout.scroll
        for _ in 0..<60 { layout.pointerMoved(to: edge); layout.step(milliseconds: 16) }
        XCTAssertGreaterThan(layout.scroll, before + 100, "held near the end, the strip scrolls by itself")
        layout.pointerUp()
        layout.settle()
        XCTAssertGreaterThan(model.tabs.firstIndex { $0.id == desktop }!, 4, "the tab went along with it")
        XCTAssertEqual(model.currentTabID, desktop)
        let place = layout.frame.tabs[desktop]!
        XCTAssertFalse(place.hidden)
        XCTAssertGreaterThanOrEqual(place.x, -0.5)
        XCTAssertLessThanOrEqual(place.x + place.width, layout.frame.viewportWidth + 0.5, "dropped, it is wholly in view")
    }

    /// With the first tab selected: the wheel notch by notch, the right count press by press and a trackpad
    /// swipe by swipe each bring every tab wholly into view, and the selected tab, close button and all, stays
    /// wholly in view throughout (held at the end it was scrolled past).
    private func assertEveryTabReachableWithTheSelectedInView(_ layout: BrowserTabStripLayout, _ ids: [UUID],
                                                             file: StaticString = #filePath, line: UInt = #line) {
        func look(_ how: String, _ seen: inout Set<UUID>) {
            let frame = layout.frame
            for id in ids {
                let place = frame.tabs[id]!
                if place.hidden {
                    XCTAssertNotEqual(id, ids[0], "\(how): the selected tab is out of sight", file: file, line: line)
                    continue
                }
                XCTAssertEqual(place.visibleWidth, place.width, "\(how): a tab is cut", file: file, line: line)
                XCTAssertGreaterThanOrEqual(place.x, -0.5, "\(how): a tab starts before the strip", file: file, line: line)
                XCTAssertLessThanOrEqual(place.x + place.width, frame.viewportWidth + 0.5,
                                         "\(how): a tab ends past the strip", file: file, line: line)
                seen.insert(id)
            }
        }
        func back() {
            for _ in ids { layout.wheel(dx: 0, dy: -1, precise: false) }
            layout.settle()
        }
        var seen = Set<UUID>()
        look("at rest", &seen)
        for i in ids.indices { layout.wheel(dx: 0, dy: 1, precise: false); layout.settle(); look("notch \(i + 1)", &seen) }
        XCTAssertEqual(seen, Set(ids), "the wheel leaves a tab out of reach (stops \(layout.stops))", file: file, line: line)
        back()
        seen = []
        look("back at the start", &seen)
        for i in ids.indices { layout.page(1); layout.settle(); look("count press \(i + 1)", &seen) }
        XCTAssertEqual(seen, Set(ids), "the right count leaves a tab out of reach", file: file, line: line)
        back()
        seen = []
        for i in ids.indices {
            layout.wheel(dx: 40, dy: 0, precise: true)   // past the 14-point give: on to the next stop
            layout.settle()
            look("swipe \(i + 1)", &seen)
        }
        back()
        look("swiped back", &seen)
        XCTAssertEqual(seen, Set(ids), "a trackpad swipe leaves a tab out of reach", file: file, line: line)
    }

    /// The review's narrow window: a 483-point strip (a 343-point viewport, RichFiles' 720-point minimum window),
    /// long names (240 points), the first tab selected.
    func testInANarrowWindowEveryHiddenTabIsReachable() {
        // Two: holding the first left the second no place to rest whole. Cut short, both fit.
        var ids = [UUID(), UUID()]
        var layout = BrowserTabStripLayout()
        layout.update(order: ids, selected: ids[0], natural: [ids[0]: 240, ids[1]: 240], width: 483, metrics: .init())
        layout.settle()
        assertEveryTabReachableWithTheSelectedInView(layout, ids)
        // Three: they scroll, each at most half the 343-point viewport wide.
        ids = [UUID(), UUID(), UUID()]
        layout = BrowserTabStripLayout()
        layout.update(order: ids, selected: ids[0], natural: Dictionary(uniqueKeysWithValues: ids.map { ($0, 240) }),
                      width: 483, metrics: .init())
        layout.settle()
        XCTAssertTrue(layout.overflow)
        XCTAssertEqual(layout.viewport, 343)
        assertEveryTabReachableWithTheSelectedInView(layout, ids)
    }

    /// At 150% text a long name's tab is 360 points. The narrowest window's strip is at most the 483 points it
    /// has at 100% (the buttons beside it only grow), a viewport of at most 483 - 2*72 - 2*4 - 4 - 48 = 279;
    /// the signed walk measured 209 (a 413-point strip).
    func testAtTheLargestTextEveryTabIsReachableWithTheSelectedInView() {
        let ids = (0..<4).map { _ in UUID() }
        let layout = BrowserTabStripLayout()
        layout.update(order: ids, selected: ids[0], natural: Dictionary(uniqueKeysWithValues: ids.map { ($0, 500) }),
                      width: 413, metrics: .scaled(1.5))
        layout.settle()
        XCTAssertTrue(layout.overflow)
        XCTAssertEqual(layout.viewport, 209)
        assertEveryTabReachableWithTheSelectedInView(layout, ids)
    }

    /// Three long-named tabs in a window widened, then narrowed to RichFiles' 720-point minimum: the strip takes
    /// only the width it is given, so + and the last tab stay inside the window (they went past its edge).
    func testTheStripNeverTakesMoreWidthThanTheWindowGivesIt() throws {
        let names = ["Quarterly board meeting materials 2026 final", "Client onboarding recordings and transcripts",
                     "Supplier contracts and signed agreements archive"]
        let (model, _, cleanup) = try browser(names)
        defer { cleanup() }
        final class Box { var width: CGFloat = 0 }
        let box = Box()
        // The tab row as BrowserView lays it out, the buttons after the strip given a fixed width.
        let row = HStack(spacing: 5) {
            BrowserTabStrip(model: model, scale: 1) { model.switchTab($0) }
                .background(GeometryReader { Color.clear.preference(key: ProbeWidth.self, value: $0.size.width) })
                .onPreferenceChange(ProbeWidth.self) { box.width = $0 }
            Color.clear.frame(width: 217, height: 36)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Never ordered on screen: the window only lays out.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 60),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: row)
        host.sizingOptions = []
        window.contentView = host
        defer { window.close() }
        func settle() {
            for _ in 0..<60 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        settle()
        XCTAssertEqual(box.width, 1120 - 20 - 5 - 217, accuracy: 1)
        window.setContentSize(NSSize(width: 720, height: 60))
        settle()
        XCTAssertEqual(host.frame.width, 720)
        XCTAssertEqual(box.width, 720 - 20 - 5 - 217, accuracy: 1, "the strip kept the width it had in the wider window")
    }

    /// A drag released without a pause, right after crossing the neighbor's middle, drops into the crossed
    /// slot: the release position decides, not the last frame the animation drew.
    func testAQuickReleaseDropsIntoTheSlotUnderThePointer() throws {
        let names = Self.tabs.prefix(4).map(\.0)
        let (model, _, cleanup) = try browser(names)
        defer { cleanup() }
        let layout = wire(model, width: Self.wide)
        let first = model.tabs[0].id
        let start = layout.frame.tabs[first]!.x + 30
        layout.pointerDown(on: first, at: start)
        var x = start
        // "Desktop" draws 133 points wide, so the slot after it starts 137 points on: the tab crosses into it
        // 68.5 points on. Moved 60 points, one frame each, it has not crossed yet.
        while x < start + 60 { x += 6; layout.pointerMoved(to: x); layout.step(milliseconds: 16) }
        XCTAssertEqual(model.tabs.map(\.title), names, "not yet past the crossing point")
        // The last move goes 82 points on, past it, and the button comes up there before the next frame.
        layout.pointerMoved(to: start + 82)
        layout.pointerUp()
        layout.settle()
        XCTAssertEqual(model.tabs.map(\.title), ["Desktop", "screen-recordings", "images", "video-files"])
        XCTAssertFalse(layout.isDragging)

        // Busy, the app can get the whole quick drag as one move, at the release point, then the release.
        let images = model.tabs[2].id
        let press = layout.frame.tabs[images]!.x + 30
        layout.pointerDown(on: images, at: press)
        layout.pointerMoved(to: press)
        layout.pointerMoved(to: press - 130)
        layout.pointerUp()
        layout.settle()
        // "screen-recordings" draws 210 points wide: its crossing point is (210 + 4) / 2 = 107 points on.
        XCTAssertEqual(model.tabs.map(\.title), ["Desktop", "images", "screen-recordings", "video-files"],
                       "one move of 130 points, past screen-recordings' crossing point")
    }

    func testAPressWithoutMovingOnlyChoosesAndEscPutsEveryTabBack() throws {
        let names = Self.tabs.prefix(4).map(\.0)
        let (model, _, cleanup) = try browser(names)
        defer { cleanup() }
        let layout = wire(model, width: Self.wide)
        let images = model.tabs[2].id
        drag(layout, images, by: 3)
        XCTAssertEqual(model.tabs.map(\.title), names, "4 px or less is a press, not a drag")
        XCTAssertEqual(model.currentTabID, images)
        drag(layout, images, by: 200, cancel: true)
        XCTAssertEqual(model.tabs.map(\.title), names, "Esc puts every tab back where it was")
        XCTAssertEqual(model.currentTabID, images)
    }

    func testTheNewOrderSurvivesSwitchingTabsAndTheSessionAfterRelaunch() throws {
        let names = Self.tabs.prefix(5).map(\.0)
        let (model, root, cleanup) = try browser(names)
        defer { cleanup() }
        let moved = model.tabs[4].id
        model.moveTab(moved, to: 0)
        XCTAssertEqual(model.currentTabID, moved)
        let order = ["2026-12-12_2", "screen-recordings", "Desktop", "images", "video-files"]
        XCTAssertEqual(model.tabs.map(\.title), order)
        model.switchTab(model.tabs[3].id)
        model.switchTab(moved)
        XCTAssertEqual(model.tabs.map(\.title), order, "switching tabs keeps the order")
        model.switchTab(model.tabs[2].id)
        let session = try XCTUnwrap(model.sessionData())
        let suite = "richfiles-tab-strip-relaunch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let relaunched = BrowserModel(start: root, defaults: defaults)
        XCTAssertTrue(relaunched.restoreSession(session))
        XCTAssertEqual(relaunched.tabs.map(\.title), order, "the saved session keeps the order")
        XCTAssertEqual(relaunched.tabs.firstIndex { $0.id == relaunched.currentTabID }, 2)
    }
}

private struct ProbeWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
