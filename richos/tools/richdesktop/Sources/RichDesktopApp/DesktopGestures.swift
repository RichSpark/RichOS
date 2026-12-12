import AppKit
import ApplicationServices
import RichDesktopCore

struct DesktopResizeDrag {
    private static let insideBand: CGFloat = 8
    private static let outsideBand: CGFloat = 6
    private static let corner: CGFloat = 16

    static func isAtEdge(_ point: CGPoint, of frame: CGRect) -> Bool {
        let drag = Self(frame: frame, at: point)
        return drag.horizontal || drag.vertical
    }

    static func window(at point: CGPoint, in stack: [WindowOrderEntry]) -> WindowOrderEntry? {
        let underPointer = stack.first { $0.frame.contains(point) }
        // Keep a painted resize edge with its own window. A foreground
        // window's outside band otherwise takes priority over content behind it.
        if let row = underPointer, point.x > row.frame.minX, point.y > row.frame.minY,
           isAtEdge(point, of: row.frame) {
            return row
        }
        for row in stack {
            if row == underPointer { return row }
            let band = row.frame.insetBy(dx: -outsideBand, dy: -outsideBand)
            guard (band.minX...band.maxX).contains(point.x), (band.minY...band.maxY).contains(point.y) else { continue }
            if let underPointer {
                let overlap = row.frame.intersection(underPointer.frame)
                guard overlap.width > 0, overlap.height > 0 else { continue }
            }
            return row
        }
        return nil
    }

    private let leading: Bool
    private let top: Bool
    private var horizontal: Bool
    private var vertical: Bool
    private var magnet = WindowMagnet()
    var snaps: [WindowMagnet.Snap] { magnet.snaps }
    var edges: [WindowEdge] {
        var result: [WindowEdge] = []
        if horizontal { result.append(leading ? .left : .right) }
        if vertical { result.append(top ? .top : .bottom) }
        return result
    }

    init(frame: CGRect, at point: CGPoint, sharedEdge: WindowEdge? = nil) {
        leading = point.x < frame.midX
        top = point.y < frame.midY
        if let sharedEdge {
            horizontal = sharedEdge.acrossWidth
            vertical = !horizontal
            return
        }
        let dx = leading ? point.x - frame.minX : frame.maxX - point.x
        let dy = top ? point.y - frame.minY : frame.maxY - point.y
        let side = dx <= min(Self.insideBand, frame.width * 0.25)
        let cap = dy <= min(Self.insideBand, frame.height * 0.25)
        horizontal = side || (cap && dx <= Self.corner)
        vertical = cap || (side && dy <= Self.corner)
    }

    func guides(of frame: CGRect) -> [CGRect] {
        let x = leading ? frame.minX : frame.maxX
        let y = top ? frame.minY : frame.maxY
        let side = CGRect(x: x - 1, y: frame.minY, width: 2, height: frame.height)
        let cap = CGRect(x: frame.minX, y: y - 1, width: frame.width, height: 2)
        if horizontal && vertical { return [side, cap] }
        if horizontal { return [side] }
        if vertical { return [cap] }
        return [side, cap]
    }

    var cursor: NSCursor {
        if horizontal && vertical {
            if #available(macOS 15, *) {
                let corner: NSCursor.FrameResizePosition = top
                    ? (leading ? .topLeft : .topRight) : (leading ? .bottomLeft : .bottomRight)
                return .frameResize(position: corner, directions: .all)
            }
            return .crosshair
        }
        if horizontal { return .resizeLeftRight }
        if vertical { return .resizeUpDown }
        return .openHand
    }

    mutating func frame(from original: CGRect, by delta: CGPoint, inside safe: CGRect,
                        minimum: CGSize = CGSize(width: 1, height: 1)) -> CGRect {
        // At a side or a corner the grab point sets the axes. Inside the
        // window the first movement picks an axis for the rest of the drag.
        if !horizontal && !vertical {
            horizontal = abs(delta.x) >= abs(delta.y)
            vertical = !horizontal
        }
        var result = original
        if horizontal {
            let smallest = min(original.width, minimum.width)
            if leading {
                result.origin.x = min(original.maxX - smallest, max(min(safe.minX, original.minX), original.minX + delta.x.rounded()))
                result.size.width = original.maxX - result.minX
            } else {
                result.size.width = max(smallest, min(max(safe.maxX, original.maxX) - original.minX, original.width + delta.x.rounded()))
            }
        }
        if vertical {
            let smallest = min(original.height, minimum.height)
            if top {
                result.origin.y = min(original.maxY - smallest, max(min(safe.minY, original.minY), original.minY + delta.y.rounded()))
                result.size.height = original.maxY - result.minY
            } else {
                result.size.height = max(smallest, min(max(safe.maxY, original.maxY) - original.minY, original.height + delta.y.rounded()))
            }
        }
        return result
    }

    mutating func aligned(_ frame: CGRect, of source: WindowOrderEntry, beside stack: [WindowOrderEntry],
                          inside safe: CGRect, screen: CGRect? = nil,
                          minimum: CGSize = CGSize(width: 1, height: 1),
                          excluding connected: Set<CGWindowID> = [],
                          allows: (WindowEdge, CGFloat) -> Bool = { _, _ in true },
                          isCurrent: (WindowOrderEntry) -> Bool) -> CGRect {
        let screen = screen ?? safe
        let peers = exposedWindowEdges(in: stack, on: screen, excluding: connected.union([source.number])).filter(isCurrent)
        return magnet.resizing(frame, edges: edges, beside: peers, inside: safe, screen: screen) { edge, value in
            let proposed = edge.resize(frame, by: value - edge.at(frame))
            let axis = edge.acrossWidth
            let allowed = axis ? min(safe.minX, source.frame.minX)...max(safe.maxX, source.frame.maxX)
                               : min(safe.minY, source.frame.minY)...max(safe.maxY, source.frame.maxY)
            let smallest = min(edge.length(of: source.frame), axis ? minimum.width : minimum.height)
            return allowed.contains(value) && edge.length(of: proposed) >= smallest && allows(edge, value)
        }
    }

}

/// The native Desktop stays visible while a deliberate modifier drag draws
/// a selection over it. Compact tiles retain the original AX element.
@MainActor
final class DesktopGestures: NSObject {
    private static let tileMinimum = WindowEdgeResizePlan.compactMinimum

    struct CompactRecord: Codable {
        let identity: WorkspaceWindow.Attachment
        let original: CGRect
        let minimum: CGSize
        var home: RestingDesktop.Display
        var frame: CGRect
        var parkingX: CGFloat
        var observed: CGRect?
        var name: String?
        var bundle: String?
        var closureReported: Bool?

        var canRecoverOnRelaunch: Bool {
            bundle != nil && observed.map { abs($0.minX - parkingX) < 0.5 } == true
        }
    }

    private static let recordURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/RichDesktop/Compact Windows.json")

    private(set) var compactRecords: [CompactRecord] = {
        guard let data = try? Data(contentsOf: recordURL) else { return [] }
        return (try? JSONDecoder().decode([CompactRecord].self, from: data)) ?? []
    }()

    func record(_ record: CompactRecord) -> Bool {
        let next = compactRecords.filter { $0.identity != record.identity } + [record]
        return save(next)
    }

    private func save(_ records: [CompactRecord]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: Self.recordURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: Self.recordURL, options: .atomic)
            compactRecords = records
            return true
        } catch {
            return false
        }
    }

    func clearRecord(_ identity: WindowIdentity) {
        _ = save(compactRecords.filter { $0.identity.identity != identity })
    }

    struct Tile {
        let window: NativeWindow
        let minimum: CGSize
        var parkedFrame: CGRect
        var frame: CGRect
        var display: DisplayCoordinates
        var home: RestingDesktop.Display
        var homeFrame: CGRect
        let working: Bool
        let panel: DesktopControlPanel
    }

    struct Gesture {
        let start: CGPoint
        let display: DisplayCoordinates
        let press: UInt64
        let kind: DockInput.DirectGesture
        let stack: [WindowOrderEntry]
        let numbers: [UUID: CGWindowID]
        let targets: CanvasGeometry.SweepTargets
        let resize: WindowOrderEntry?
        var resizeDrag: DesktopResizeDrag?
        var resizeLines: [ConnectedWindowLine] = []
        var didDrag = false
        var resizeSuffix = ""
    }

    private struct SweepPicture {
        let rectangle: CGRect
        let point: CGPoint
        let rows: [WindowOrderEntry]
    }

    let input = DockInput(direct: true)
    private var displays: [DisplayCoordinates] = []
    private var mainDisplay: DisplayCoordinates?
    private var selectedTile: WindowIdentity?
    private var bubbleTile: WindowIdentity?
    private var bubbleTimer: Timer?
    private var bubble: DesktopControlPanel?
    private var gesture: Gesture?
    private var sweepPicture: SweepPicture?
    private var sweepProbe: Task<Void, Never>?
    private var changedSweepRows = Set<CGWindowID>()
    private var blockedSweepRows = Set<CGWindowID>()
    private var tileMoveMagnet: WindowMagnet?
    private var tileResizeDrag: DesktopResizeDrag?
    private var tileResizeStack: [WindowOrderEntry] = []
    private var tileResizeLines: [WindowEdge: ConnectedWindowLine] = [:]
    private var tileResizeNoticed: [WindowEdge: CGWindowID] = [:]
    private var mixedTileResize: WindowOrderEntry?
    private var overlay: NSPanel?
    private let picture = DesktopGesturePicture()
    private var armed = false
    private var armHoverMonitor: Any?
    private var armHoverRow: WindowOrderEntry?
    private var armHoverAccess: DesktopWindowAccess?
    private var armHoverCheck: Task<Void, Never>?
    var ownsPointer: Bool { armed || gesture != nil || tileResizeDrag != nil || tileMoveMagnet != nil }
    private(set) var tiles: [WindowIdentity: Tile] = [:]
    private(set) var workingTiles: [WindowIdentity: Tile] = [:]
    var waitingForDisplay: Int {
        let present = Set(displays.compactMap { RestingDesktop.Display(coordinates: $0)?.id })
        return tiles.values.count { !present.contains($0.home.id) }
    }
    private var visible = false
    var onSweep: (([WindowOrderEntry], DisplayCoordinates) -> Void)?
    enum ResizePhase { case change, release, cancel }
    var onResize: ((WindowOrderEntry, CGRect, DisplayCoordinates, Bool, ResizePhase, [ConnectedWindowLine], Bool) -> Void)?
    var nativeMembers: Set<CGWindowID>?
    var linkedWindows = Set<CGWindowID>()
    var onOpen: ((WindowIdentity) -> Void)?
    var onResizeLimit: ((String) -> Void)?
    var onDisarm: (() -> Void)?

    override init() {
        super.init()
        input.pointer = { [weak self] in self?.receive($0) }
        input.cancel = { [weak self] _ in self?.cancel() }
        input.lost = { [weak self] in self?.cancel() }
    }

    func enable(_ enabled: Bool, showTiles: Bool, showWorkingTiles: Bool = false) {
        let next = NSScreen.screens.compactMap(DisplayCoordinates.init(screen:))
        if displays != next {
            displays = next
            mainDisplay = next.first { $0.id == CGMainDisplayID() } ?? next.first
            input.setDirectAreas(next.map(\.nativeSafeFrame))
            cancel()
            relocateTiles()
        }
        if !enabled { cancel() }
        input.observeNativeEdges(enabled, excluding: linkedWindows, within: nativeMembers)
        if enabled { input.start() }
        for tile in workingTiles.values where tile.panel.isVisible != showWorkingTiles {
            if showWorkingTiles { tile.panel.orderFrontRegardless() }
            else { tile.panel.orderOut(nil) }
        }
        if visible != showTiles {
            visible = showTiles
            if !visible { deselect() }
            for tile in tiles.values {
                if visible { tile.panel.orderFrontRegardless() }
                else { tile.panel.orderOut(nil) }
            }
        }
        updateCompactEdgeTargets()
    }

    private func updateCompactEdgeTargets() {
        let shown = visible ? tiles : workingTiles
        input.setCompactEdgeTargets(Set(shown.values.compactMap { tile in
            let number = tile.panel.windowNumber
            return tile.panel.isVisible && number > 0 ? CGWindowID(number) : nil
        }))
    }

    private var checkingReopens = Set<WindowIdentity>()
    private var unconfirmedReopens = Set<WindowIdentity>()

    // The lock animation scales WindowServer rectangles without moving the
    // windows. Require the app itself to confirm any apparent reopening.
    nonisolated static func confirmedReopen(_ candidate: WindowOrderEntry, native: CGRect?,
                                            current: WindowOrderEntry?) -> Bool {
        native == candidate.frame && current == candidate
    }

    func forgetReopenedTiles(in stack: @autoclosure () -> [WindowOrderEntry]) {
        guard visible, !tiles.isEmpty else { return }
        let stack = stack()
        for tile in tiles.values {
            let window = tile.window
            let identity = window.identity
            if window.application.isTerminated {
                remove(identity)
                if !compactRecords.contains(where: { $0.identity.identity == identity && $0.canRecoverOnRelaunch }) {
                    clearRecord(identity)
                }
                continue
            }
            guard let row = stack.first(where: { $0.number == identity.number && $0.process == identity.process }),
                  row.frame != tile.parkedFrame,
                  displays.contains(where: { row.frame.intersection($0.nativeFrame).width > 1 }) else {
                unconfirmedReopens.remove(identity)
                continue
            }
            guard checkingReopens.insert(identity).inserted else { continue }
            let span = DesktopTiming.Span()
            Task { [weak self] in
                let native = await Task.detached { window.currentFrame() }.value
                guard let self else { return }
                defer { self.checkingReopens.remove(identity) }
                guard self.visible, let live = self.tiles[identity], live.panel === tile.panel,
                      live.parkedFrame == tile.parkedFrame, live.display == tile.display,
                      window.isCurrent(in: [row]) else { return }
                let confirmed = Self.confirmedReopen(row, native: native, current: WindowAccessibility.row(row.number))
                if confirmed || self.unconfirmedReopens.insert(identity).inserted {
                    DesktopTiming.record(.desktopReopen, span: span, outcome: confirmed ? .complete : .unavailable,
                                         total: 1, confirmed: confirmed ? 1 : 0,
                                         compactReason: confirmed ? .appReopened : .unconfirmedFrame)
                }
                guard confirmed else { return }
                self.remove(identity)
                self.clearRecord(identity)
            }
        }
    }

    func add(_ window: NativeWindow, at frame: CGRect, on display: DisplayCoordinates, minimum: CGSize,
             parked: CGRect, record: CompactRecord, working: Bool = false) {
        let frame = Self.tileFrame(frame, in: display.nativeSafeFrame)
        let panel = DesktopControlPanel(contentRect: display.appKitRect(fromNative: frame),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.managed, .ignoresCycle, .fullScreenNone]
        panel.isOpaque = false
        let button = DesktopTileButton(frame: CGRect(origin: .zero, size: frame.size))
        button.windowName = window.title
        button.image = window.application.icon
        button.setAccessibilityLabel(window.displayName)
        button.setAccessibilityHelp("Drag to move, or drag an edge to resize. Double-click or press Return to open.")
        let identity = window.identity
        button.onClick = { [weak self] open in
            if open { self?.onOpen?(identity) }
            else { self?.select(identity) }
        }
        button.onHover = { [weak self] inside in self?.tileHover(identity, inside: inside) }
        button.onDrag = { [weak self] original, point, delta, ended in
            self?.dragTile(identity, from: original, at: point, by: delta, ended: ended)
        }
        button.onCancel = { [weak self] in
            guard let self else { return }
            self.cancelTileResize()
            if let tile = self.visibleTile(identity) { self.update(tile, to: tile.frame, remember: false) }
            self.deselect()
        }
        panel.title = window.displayName
        panel.contentView = button
        panel.backgroundColor = .clear
        let tile = Tile(window: window, minimum: minimum, parkedFrame: parked, frame: frame, display: display,
                        home: record.home, homeFrame: record.frame, working: working, panel: panel)
        if working { workingTiles[identity] = tile }
        else { tiles[identity] = tile }
        if working || visible { panel.orderFrontRegardless() }
        updateCompactEdgeTargets()
    }

    func update(_ tile: Tile, to frame: CGRect, on display: DisplayCoordinates? = nil, remember: Bool = true) {
        var tile = tile
        if let display { tile.display = display }
        let frame = Self.tileFrame(frame, in: tile.display.nativeSafeFrame)
        tile.frame = frame
        if remember, !tile.working, displays.contains(where: { RestingDesktop.Display(coordinates: $0)?.id == tile.home.id }),
           let home = RestingDesktop.Display(coordinates: tile.display),
           var saved = compactRecords.first(where: { $0.identity.identity == tile.window.identity }) {
            tile.home = home
            tile.homeFrame = frame
            saved.home = home
            saved.frame = frame
            _ = record(saved)
        }
        tile.panel.setFrame(tile.display.appKitRect(fromNative: frame), display: true)
        if tile.working { workingTiles[tile.window.identity] = tile }
        else { tiles[tile.window.identity] = tile }
    }

    static func tileFrame(_ frame: CGRect, in safe: CGRect) -> CGRect {
        let width = min(safe.width, max(tileMinimum.width, frame.width))
        let height = min(safe.height, max(tileMinimum.height, frame.height))
        return CGRect(x: max(safe.minX, min(frame.minX, safe.maxX - width)),
                      y: max(safe.minY, min(frame.maxY - height, min(frame.minY, safe.maxY - height))),
                      width: width, height: height)
    }

    static func displayIndex(for center: CGPoint, in frames: [CGRect], keeping start: Int? = nil) -> Int? {
        func distance(_ frame: CGRect) -> CGFloat {
            let dx = max(0, frame.minX - center.x, center.x - frame.maxX)
            let dy = max(0, frame.minY - center.y, center.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return frames.indices.min { left, right in
            let a = distance(frames[left])
            let b = distance(frames[right])
            return a == b ? left == start : a < b
        }
    }

    private func relocateTiles() {
        guard let mainDisplay else { return }
        for tile in Array(tiles.values) {
            if let home = displays.first(where: { RestingDesktop.Display(coordinates: $0)?.id == tile.home.id }) {
                let frame = tile.homeFrame.offsetBy(dx: home.nativeFrame.minX - tile.home.frame.minX,
                                                   dy: home.nativeFrame.minY - tile.home.frame.minY)
                update(tile, to: frame, on: home, remember: false)
            } else if let waiting = displays.first(where: { $0.id == tile.display.id }) {
                update(tile, to: tile.frame, on: waiting, remember: false)
            } else {
                let frame = tile.homeFrame.offsetBy(dx: mainDisplay.nativeFrame.minX - tile.home.frame.minX,
                                                   dy: mainDisplay.nativeFrame.minY - tile.home.frame.minY)
                update(tile, to: frame, on: mainDisplay, remember: false)
            }
        }
    }

    private func dragTile(_ identity: WindowIdentity, from original: CGRect, at point: CGPoint,
                          by delta: CGPoint, ended: Bool) {
        guard let tile = visibleTile(identity), tile.panel.isVisible else { return }
        deselect()
        let display = tile.display
        var proposed = original.offsetBy(dx: delta.x, dy: delta.y)
        if DesktopResizeDrag.isAtEdge(point, of: original) {
            guard let resized = resizeTile(tile, from: original, at: point, by: delta, ended: ended) else { return }
            proposed = resized
        } else {
            let center = CGPoint(x: proposed.midX, y: proposed.midY)
            if let screen = displays.first(where: { $0.appKitFrame.contains(center) }) {
                var magnet = tileMoveMagnet ?? WindowMagnet()
                let frame = screen.nativeRect(fromAppKit: proposed)
                let peers = exposedWindowEdges(in: stack(on: screen), on: screen.nativeFrame,
                                               excluding: [CGWindowID(tile.panel.windowNumber)])
                let aligned = magnet.moving(frame, beside: peers, inside: screen.nativeSafeFrame, screen: screen.nativeFrame)
                proposed = screen.appKitRect(fromNative: aligned)
                tileMoveMagnet = magnet
                if !ended { showMagnet(magnet.snaps, frame: aligned, on: screen) }
            } else {
                clearTileResize()
            }
        }
        if ended {
            clearTileResize()
            let center = CGPoint(x: proposed.midX, y: proposed.midY)
            let start = displays.firstIndex { $0.id == display.id }
            let index = Self.displayIndex(for: center, in: displays.map(\.appKitFrame), keeping: start)
            let destination = index.map { displays[$0] } ?? display
            update(tile, to: destination.nativeRect(fromAppKit: proposed), on: destination)
        } else {
            tile.panel.setFrame(proposed, display: true)
        }
    }

    private func resizeTile(_ tile: Tile, from original: CGRect, at point: CGPoint,
                            by delta: CGPoint, ended: Bool) -> CGRect? {
        let display = tile.display
        let base = display.nativeRect(fromAppKit: original)
        let start = display.nativeRect(fromAppKit: CGRect(origin: point, size: .zero)).origin
        let limit = displays.reduce(CGRect.null) { $0.union($1.nativeSafeFrame) }
        var resize = tileResizeDrag ?? DesktopResizeDrag(frame: base, at: start)
        let source = WindowOrderEntry(number: CGWindowID(tile.panel.windowNumber),
                                      process: ProcessInfo.processInfo.processIdentifier, frame: base)
        if tileResizeDrag == nil {
            tileResizeStack = stack(on: display)
            let peers = exposedWindowEdges(in: tileResizeStack, on: display.nativeFrame,
                                           excluding: linkedWindows.union([source.number]))
            tileResizeLines = Dictionary(uniqueKeysWithValues: resize.edges.map {
                ($0, ConnectedWindowLine(source: source, edge: $0, peers: peers, tolerance: 0.5 / display.scale))
            })
        }
        tileResizeDrag = resize
        let nativeDelta = CGPoint(x: delta.x, y: -delta.y)
        var frame = resize.frame(from: base, by: nativeDelta, inside: limit, minimum: Self.tileMinimum)
        let mixed = tileResizeLines.values.contains { line in
            line.members.dropFirst().contains { self.tile(number: $0.row.number) == nil }
        }
        if mixed {
            let lines = resize.edges.compactMap { tileResizeLines[$0] }
            let neighbors = Set(lines.flatMap { $0.members.map(\.row.number) })
            let proposed = frame
            frame = resize.aligned(frame, of: source, beside: tileResizeStack, inside: display.nativeSafeFrame,
                                   screen: display.nativeFrame, minimum: Self.tileMinimum, excluding: neighbors) {
                !ended || WindowAccessibility.row($0.number) == $0
            }
            mixedTileResize = source
            if ended { clearTileResize() }
            onResize?(source, frame, display, frame != proposed, ended ? .release : .change, lines, false)
            return nil
        }
        var stopped: String?
        func limited(_ edge: WindowEdge, _ movement: CGFloat) -> (CGFloat, ConnectedWindowLine.Member?) {
            tileResizeLines[edge]?.limit(movement) { _ in Self.tileMinimum } ?? (movement, nil)
        }
        for edge in resize.edges {
            let movement = edge.at(frame) - edge.at(base)
            let (allowed, member) = limited(edge, edge.delta(nativeDelta))
            if abs(allowed) < abs(movement) {
                frame = edge.resize(frame, by: allowed - movement)
            }
            if let member, let name = self.tile(number: member.row.number)?.window.application.localizedName {
                let dimension = edge.acrossWidth ? "width" : "height"
                stopped = "\(name)’s icon: smallest \(dimension), 96 pt"
                if tileResizeNoticed[edge] != member.row.number {
                    tileResizeNoticed[edge] = member.row.number
                    onResizeLimit?("\(name)’s icon is at its smallest \(dimension): 96 pt. The edge stops here.")
                }
            }
        }
        let connected = Set(tileResizeLines.values.flatMap { $0.members.map(\.row.number) })
        if display.nativeFrame.contains(CGPoint(x: frame.midX, y: frame.midY)),
           display.nativeSafeFrame.contains(frame) {
            frame = resize.aligned(frame, of: source, beside: tileResizeStack, inside: display.nativeSafeFrame,
                                   screen: display.nativeFrame, minimum: Self.tileMinimum, excluding: connected,
                                   allows: { edge, value in
                let change = value - edge.at(base)
                return limited(edge, change).0 == change
            }) { !ended || WindowAccessibility.row($0.number) == $0 }
        }
        var frames: [CGWindowID: CGRect] = [:]
        var guides: [CGRect] = []
        for edge in resize.edges {
            guard let line = tileResizeLines[edge], line.members.count > 1 else { continue }
            let change = edge.at(frame) - edge.at(base)
            guides.append(edge.line(in: frame))
            for neighbor in line.members.dropFirst() {
                let number = neighbor.row.number
                let preview = neighbor.edge.resize(frames[number] ?? neighbor.row.frame, by: change)
                frames[number] = preview
                guides.append(neighbor.edge.line(in: preview))
            }
        }
        for (number, frame) in frames {
            guard let neighbor = self.tile(number: number) else { continue }
            if ended { update(neighbor, to: frame) }
            else { neighbor.panel.setFrame(display.appKitRect(fromNative: frame), display: true) }
        }
        tileResizeDrag = resize
        if !ended {
            let names = frames.keys.sorted().compactMap { self.tile(number: $0)?.window.application.localizedName }
            let connected = names.isEmpty ? nil : ListFormatter.localizedString(byJoining: names)
                + (names.count == 1 ? " stays connected" : " stay connected")
            draw(rectangle: .zero, frames: [], display: display, snaps: resize.snaps, magnetFrame: frame,
                 fill: false, caption: stopped ?? connected ?? resizeSize(frame) + " · compact",
                 pointer: CGPoint(x: start.x + nativeDelta.x, y: start.y + nativeDelta.y), guides: guides)
        }
        return display.appKitRect(fromNative: frame)
    }

    private func cancelTileResize() {
        if let hit = mixedTileResize, let tile = tile(number: hit.number) {
            onResize?(hit, hit.frame, tile.display, false, .cancel, Array(tileResizeLines.values), false)
        }
        clearTileResize()
    }

    private func clearTileResize() {
        guard tileResizeDrag != nil || tileMoveMagnet != nil else { return }
        let delegated = mixedTileResize != nil
        mixedTileResize = nil
        tileMoveMagnet = nil
        tileResizeDrag = nil
        tileResizeStack = []
        let members = Set(tileResizeLines.values.flatMap { $0.members.map(\.row.number) })
        for number in members where !delegated {
            if let tile = tile(number: number) {
                tile.panel.setFrame(tile.display.appKitRect(fromNative: tile.frame), display: true)
            }
        }
        tileResizeLines = [:]
        tileResizeNoticed = [:]
        overlay?.orderOut(nil)
        overlay = nil
    }

    func updateParking(_ identity: WindowIdentity, to frame: CGRect) {
        tiles[identity]?.parkedFrame = frame
    }

    func remove(_ identity: WindowIdentity) {
        unconfirmedReopens.remove(identity)
        if selectedTile == identity || bubbleTile == identity { deselect() }
        tiles.removeValue(forKey: identity)?.panel.close()
        updateCompactEdgeTargets()
    }

    func removeWorkingTile(_ identity: WindowIdentity) {
        if selectedTile == identity || bubbleTile == identity { deselect() }
        workingTiles.removeValue(forKey: identity)?.panel.close()
        updateCompactEdgeTargets()
    }

    private func visibleTile(_ identity: WindowIdentity) -> Tile? {
        visible ? tiles[identity] : workingTiles[identity]
    }

    func tile(number: CGWindowID) -> Tile? {
        (visible ? tiles : workingTiles).values.first { $0.panel.windowNumber == Int(number) }
    }

    func selectTile(_ identity: WindowIdentity) { select(identity) }

    private func select(_ identity: WindowIdentity) {
        guard let tile = visibleTile(identity), let button = tile.panel.contentView as? DesktopTileButton else { return }
        deselect()
        selectedTile = identity
        button.selected = true
        tile.panel.takeKey()
        tile.panel.makeFirstResponder(button)
        showBubble(for: identity, selected: true)
    }

    private func deselect() {
        if let identity = selectedTile, let button = visibleTile(identity)?.panel.contentView as? DesktopTileButton {
            button.selected = false
        }
        selectedTile = nil
        bubbleTimer?.invalidate()
        bubble?.close()
        bubble = nil
        bubbleTile = nil
    }

    private func tileHover(_ identity: WindowIdentity, inside: Bool) {
        guard visibleTile(identity)?.panel.isVisible == true, selectedTile == nil else { return }
        bubbleTimer?.invalidate()
        let timer = Timer(timeInterval: inside ? 0.38 : 0.26, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.selectedTile == nil else { return }
                if inside { self.showBubble(for: identity, selected: false) }
                else { self.deselect() }
            }
        }
        bubbleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func showBubble(for identity: WindowIdentity, selected: Bool) {
        guard let tile = visibleTile(identity) else { return }
        bubble?.close()
        let panel = DesktopControlPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.ignoresMouseEvents = !selected
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        panel.contentView = background
        let name = NSTextField(labelWithString: tile.window.displayName)
        name.font = DesktopFonts.text(14, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [name])
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        if selected {
            let open = NSButton(title: "Open Window", target: self, action: #selector(openSelectedTile))
            open.bezelStyle = .rounded
            content.addArrangedSubview(open)
            content.addArrangedSubview(NSTextField(labelWithString: "Return"))
        }
        let size = NSSize(width: min(460, content.fittingSize.width + 24), height: 40)
        let safe = tile.display.appKitSafeFrame
        let frame = tile.panel.frame
        let y = frame.maxY + size.height + 10 <= safe.maxY ? frame.maxY + 10 : frame.minY - size.height - 10
        let x = min(safe.maxX - size.width, max(safe.minX, frame.midX - size.width / 2))
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            content.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
        panel.setFrame(CGRect(x: x, y: max(safe.minY, y), width: size.width, height: size.height), display: true)
        bubble = panel
        bubbleTile = identity
        panel.orderFrontRegardless()
    }

    @objc private func openSelectedTile() {
        if let selectedTile { onOpen?(selectedTile) }
    }

    func stack(on display: DisplayCoordinates) -> [WindowOrderEntry] {
        let parked = Set((visible ? tiles : workingTiles).values.map { $0.window.identity.number })
        return WindowAccessibility.order().filter { row in
            !parked.contains(row.number) && row.frame.intersects(display.nativeSafeFrame) &&
                (tile(number: row.number) != nil || (nativeMembers?.contains(row.number) != false &&
                    row.process != ProcessInfo.processInfo.processIdentifier))
        }
    }

    func cancel(notifyResize: Bool = true) {
        if notifyResize { cancelTileResize() }
        else { clearTileResize() }
        sweepProbe?.cancel()
        sweepProbe = nil
        sweepPicture = nil
        changedSweepRows.removeAll()
        blockedSweepRows.removeAll()
        stopArmHover()
        if notifyResize, let gesture, let row = gesture.resize {
            onResize?(row, row.frame, gesture.display, false, .cancel, gesture.resizeLines, gesture.kind == .resize)
        }
        if armed {
            armed = false
            onDisarm?()
        }
        gesture = nil
        input.finish()
        overlay?.orderOut(nil)
        overlay = nil
    }

    func cancelIfArmed() {
        if armed { cancel() }
    }

    func arm(_ kind: DockInput.DirectGesture) -> Bool {
        cancel()
        guard input.arm(kind) else { return false }
        armed = true
        if kind == .resize {
            armHoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.showArmedEdge() }
            }
            showArmedEdge()
        } else {
            NSCursor.crosshair.set()
        }
        return true
    }

    private func stopArmHover() {
        if let armHoverMonitor {
            NSEvent.removeMonitor(armHoverMonitor)
            self.armHoverMonitor = nil
        }
        clearArmHover()
    }

    private func clearArmHover() {
        armHoverCheck?.cancel()
        armHoverCheck = nil
        armHoverRow = nil
        armHoverAccess = nil
    }

    private func showArmedEdge() {
        let pointer = NSEvent.mouseLocation
        guard let display = displays.first(where: { $0.appKitSafeFrame.contains(pointer) }) else {
            clearArmHover()
            overlay?.orderOut(nil)
            return
        }
        let native = display.nativeRect(fromAppKit: CGRect(origin: pointer, size: .zero)).origin
        guard let row = DesktopResizeDrag.window(at: native, in: stack(on: display)) else {
            clearArmHover()
            overlay?.orderOut(nil)
            NSCursor.arrow.set()
            return
        }
        if tile(number: row.number) == nil {
            if armHoverRow != row {
                clearArmHover()
                armHoverRow = row
                armHoverCheck = Task { [weak self] in
                    let access = await Task.detached { WindowAccessibility.desktopAccess(to: row) }.value
                    guard let self, !Task.isCancelled, self.armed, self.armHoverRow == row else { return }
                    self.armHoverAccess = access
                    self.showArmedEdge()
                }
            }
            guard armHoverAccess == .available else {
                overlay?.orderOut(nil)
                if armHoverAccess != nil { NSCursor.operationNotAllowed.set() }
                return
            }
        } else {
            clearArmHover()
        }
        let resize = DesktopResizeDrag(frame: row.frame, at: native)
        resize.cursor.set()
        draw(rectangle: .zero, frames: [], display: display, fill: false, guides: resize.guides(of: row.frame))
    }

    private func receive(_ event: DockInput.Pointer) {
        if event.type == .leftMouseDown {
            stopArmHover()
            overlay?.orderOut(nil)
            overlay = nil
            armed = false
            onDisarm?()
            guard let kind = event.gesture, input.ready,
                  let display = displays.first(where: { $0.nativeSafeFrame.contains(event.point) }) else { return }
            let stack = stack(on: display)
            let hit = kind.resizes ? event.pressedWindow ?? DesktopResizeDrag.window(at: event.point, in: stack) : nil
            if kind.resizes && hit == nil { cancel(); return }
            let members = stack.map { CanvasGeometry.Member(id: UUID(), frame: $0.frame, groups: []) }
            gesture = Gesture(start: event.point, display: display, press: event.press, kind: kind, stack: stack,
                              numbers: Dictionary(uniqueKeysWithValues: zip(members.map(\.id), stack.map(\.number))),
                              targets: CanvasGeometry.SweepTargets(members: members, border: 1), resize: hit,
                              resizeDrag: hit.map {
                                  DesktopResizeDrag(frame: $0.frame, at: event.point, sharedEdge: event.sharedEdge)
                              })
            return
        }
        guard let gesture, gesture.press == event.press else { return }
        let delta = CGPoint(x: event.point.x - gesture.start.x, y: event.point.y - gesture.start.y)
        let released = event.type == .leftMouseUp
        if released { cancel(notifyResize: false) }
        guard (gesture.didDrag || hypot(delta.x, delta.y) >= 4), input.ready else {
            if released, let row = gesture.resize {
                onResize?(row, row.frame, gesture.display, false, .cancel, gesture.resizeLines, gesture.kind == .resize)
            }
            return
        }
        self.gesture?.didDrag = true
        if gesture.kind.resizes, let hit = gesture.resize, var drag = gesture.resizeDrag {
            let safe = gesture.display.nativeSafeFrame
            // A native window can reach its own minimum at or below the icon
            // floor. Keep the pointer's travel beyond that floor available
            // for detecting when to turn the window into its icon.
            let minimum = gesture.kind == .resize && tile(number: hit.number) == nil
                ? CGSize(width: 1, height: 1) : Self.tileMinimum
            let proposed = drag.frame(from: hit.frame, by: delta, inside: safe, minimum: minimum)
            let lines: [ConnectedWindowLine]
            if gesture.resizeLines.isEmpty {
                let peers = exposedWindowEdges(in: gesture.stack, on: gesture.display.nativeFrame,
                                               excluding: linkedWindows.union([hit.number]))
                lines = drag.edges.map { edge in
                    ConnectedWindowLine(source: hit, edge: edge, peers: peers, tolerance: 0.5 / gesture.display.scale)
                }
            } else {
                lines = gesture.resizeLines
            }
            let connected = Set(lines.flatMap { $0.members.map(\.row.number) })
            let frame = drag.aligned(proposed, of: hit, beside: gesture.stack, inside: safe,
                                     screen: gesture.display.nativeFrame, minimum: minimum,
                                     excluding: connected) { neighbor in
                !released || WindowAccessibility.row(neighbor.number) == neighbor
            }
            if !released {
                self.gesture?.resizeDrag = drag
                self.gesture?.resizeLines = lines
                let preview = WindowEdgeResizePlan.iconFrame(frame, along: drag.edges)
                let label = resizeSize(preview) + gesture.resizeSuffix
                draw(rectangle: preview, frames: [], display: gesture.display, snaps: drag.snaps,
                     fill: false, caption: label, pointer: event.point)
                if !gesture.didDrag { announceResize(label) }
            }
            onResize?(hit, frame, gesture.display, frame != proposed, released ? .release : .change, lines, gesture.kind == .resize)
        } else {
            let rectangle = CGRect(origin: gesture.start, size: CGSize(width: delta.x, height: delta.y))
                .standardized.intersection(gesture.display.nativeSafeFrame)
            let selected = Set(gesture.targets.touched(by: rectangle).compactMap { gesture.numbers[$0] })
            let rows = gesture.stack.filter { selected.contains($0.number) }
            if released {
                onSweep?(rows, gesture.display)
            } else {
                sweepPicture = SweepPicture(rectangle: rectangle, point: event.point, rows: rows)
                drawSweep(on: gesture.display)
            }
        }
    }

    func checkActiveWindows() {
        guard let gesture else { return }
        if gesture.didDrag, let row = gesture.resize, WindowAccessibility.row(row.number) == nil {
            cancel()
            return
        }
        guard sweepProbe == nil, let sweepPicture else { return }
        let selected = sweepPicture.rows.filter { tile(number: $0.number) == nil }
        guard !selected.isEmpty else { return }
        sweepProbe = Task { [weak self] in
            let (changed, blocked) = await Task.detached {
                let current = Dictionary(uniqueKeysWithValues: WindowAccessibility.order().map { ($0.number, $0) })
                let stable = selected.filter { current[$0.number] == $0 }
                let owners = Set(stable.map(\.process))
                let apps = NSWorkspace.shared.runningApplications.filter { owners.contains($0.processIdentifier) }
                let live = WindowAccessibility.visibleMatches(in: stable, applications: apps, timeout: 0.12,
                                                              includeSources: false, boundOwnerReads: true)
                return (Set(selected.filter { current[$0.number] != $0 }.map(\.number)),
                        Set(stable.filter { live[$0.number] == nil }.map(\.number)))
            }.value
            guard let self, !Task.isCancelled, self.gesture?.press == gesture.press else { return }
            self.sweepProbe = nil
            let checked = Set(selected.map(\.number))
            self.changedSweepRows.subtract(checked)
            self.changedSweepRows.formUnion(changed)
            self.blockedSweepRows.subtract(checked)
            self.blockedSweepRows.formUnion(blocked)
            self.drawSweep(on: gesture.display)
        }
    }

    private func drawSweep(on display: DisplayCoordinates) {
        guard let sweepPicture else { return }
        let remaining = sweepPicture.rows.filter { !changedSweepRows.contains($0.number) }
        let usable = remaining.filter { !blockedSweepRows.contains($0.number) }
        let warning = remaining.filter { blockedSweepRows.contains($0.number) }
        let names = usable.prefix(3).compactMap { row in
            tile(number: row.number)?.window.application.localizedName ??
                NSRunningApplication(processIdentifier: row.process)?.localizedName
        }
        let caption: String
        if usable.isEmpty { caption = warning.isEmpty ? "No windows yet" : "These windows can’t be opened" }
        else if usable.count == 1 { caption = "Let go to work with " + (names.first ?? "1 window") }
        else {
            caption = "Let go to work with \(usable.count) windows" +
                (names.isEmpty ? "" : " · " + names.joined(separator: ", "))
        }
        draw(rectangle: sweepPicture.rectangle, frames: usable.map(\.frame), display: display,
             caption: caption, pointer: sweepPicture.point, warnings: warning.map(\.frame))
    }

    func resizeRepresentation(of row: WindowOrderEntry, suffix: String) {
        guard let active = gesture, active.resize == row, active.resizeSuffix != suffix else { return }
        gesture?.resizeSuffix = suffix
        guard let current = picture.caption else { return }
        let label = resizeSize(picture.rectangle) + suffix
        picture.caption = (label, current.1)
        picture.needsDisplay = true
        announceResize(label)
    }

    private func resizeSize(_ frame: CGRect) -> String {
        "\(Int(frame.width.rounded())) × \(Int(frame.height.rounded()))"
    }

    private func announceResize(_ label: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: picture, notification: .announcementRequested,
                             userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func showResizeLine(_ guides: [CGRect], label: String?, on display: DisplayCoordinates) {
        let pointer = display.nativeRect(fromAppKit: CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin
        let snaps = picture.snaps
        draw(rectangle: .zero, frames: [], display: display, fill: false, caption: label, pointer: pointer, guides: guides)
        if label?.contains("smallest") != true { picture.snaps = snaps }
    }

    func showMagnet(_ snaps: [WindowMagnet.Snap], frame: CGRect, on display: DisplayCoordinates) {
        if snaps.isEmpty {
            overlay?.orderOut(nil)
            return
        }
        draw(rectangle: .zero, frames: [], display: display, snaps: snaps, magnetFrame: frame, fill: false)
    }

    private func draw(rectangle: CGRect, frames: [CGRect], display: DisplayCoordinates,
                      snaps: [WindowMagnet.Snap] = [], magnetFrame: CGRect? = nil, fill: Bool = true, caption: String? = nil,
                      pointer: CGPoint = .zero, guides: [CGRect] = [], warnings: [CGRect] = []) {
        let safe = display.nativeSafeFrame
        picture.rectangle = rectangle.offsetBy(dx: -safe.minX, dy: -safe.minY)
        picture.fill = fill
        picture.guides = guides.map { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
        picture.caption = caption.map { ($0, CGPoint(x: pointer.x - safe.minX, y: pointer.y - safe.minY)) }
        picture.frames = frames.map { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
        picture.warnings = warnings.map { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
        picture.snaps = snaps.compactMap { snap in
            let lines = snap.guides(in: magnetFrame ?? rectangle).map { $0.offsetBy(dx: -safe.minX, dy: -safe.minY) }
            guard let line = lines.first else { return nil }
            picture.guides.append(contentsOf: lines.dropFirst())
            let name = snap.target.flatMap { row in
                tile(number: row.number)?.window.application.localizedName ?? NSRunningApplication(processIdentifier: row.process)?.localizedName
            }
            return (line, snap.label(name: name))
        }
        picture.needsDisplay = true
        if overlay?.frame != display.appKitSafeFrame {
            overlay?.orderOut(nil)
            let panel = NSPanel(contentRect: display.appKitSafeFrame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.contentView = picture
            overlay = panel
        }
        if overlay?.isVisible == false { overlay?.orderFrontRegardless() }
    }
}

private final class DesktopTileButton: NSButton {
    var onDrag: ((CGRect, CGPoint, CGPoint, Bool) -> Void)?
    var onClick: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var windowName = ""
    var selected = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private var lastClick: TimeInterval?
    private var press: (frame: CGRect, point: CGPoint)?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited,
                                                         .cursorUpdate], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let band = bounds.insetBy(dx: 8, dy: 8)
        if !band.contains(point) {
            (point.x <= band.minX || point.x >= band.maxX ? NSCursor.resizeLeftRight : .resizeUpDown).set()
        } else { NSCursor.openHand.set() }
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func draw(_ dirtyRect: NSRect) {
        let palette = DesktopDesign(effectiveAppearance)
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        palette.card.setFill()
        border.fill()
        (selected ? palette.gold : palette.control).setStroke()
        border.lineWidth = selected ? 2 : 1
        border.stroke()
        let showsName = bounds.width >= 92 && bounds.height >= 104
        let padding = min(18, max(2, min(bounds.width, bounds.height) * 0.1))
        let area = bounds.insetBy(dx: padding, dy: padding)
        let labelSpace: CGFloat = showsName ? 22 : 0
        let side = min(256, area.width, area.height - labelSpace)
        let top = area.midY - (side + labelSpace) / 2
        if let image, side > 0 {
            image.draw(in: CGRect(x: area.midX - side / 2, y: top, width: side, height: side),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if showsName {
            let line = NSMutableParagraphStyle()
            line.alignment = .center
            line.lineBreakMode = .byTruncatingTail
            (windowName as NSString).draw(in: CGRect(x: 6, y: top + side + 4,
                width: bounds.width - 12, height: 20),
                withAttributes: [.font: DesktopFonts.text(14), .foregroundColor: palette.ink, .paragraphStyle: line])
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(selected)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onClick?(true)
        case 53:
            press = nil
            dragged = false
            lastClick = nil
            onCancel?()
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        press = (window.frame, window.convertPoint(toScreen: event.locationInWindow))
        dragged = false
        if let panel = window as? DesktopControlPanel {
            panel.takeKey()
            panel.makeFirstResponder(self)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = NSEvent.mouseLocation
        let delta = CGPoint(x: point.x - press.point.x, y: point.y - press.point.y)
        guard dragged || hypot(delta.x, delta.y) >= 4 else { return }
        dragged = true
        lastClick = nil
        onDrag?(press.frame, press.point, delta, false)
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        guard let press else { return }
        if dragged {
            let point = NSEvent.mouseLocation
            onDrag?(press.frame, press.point, CGPoint(x: point.x - press.point.x, y: point.y - press.point.y), true)
            return
        }
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let open = lastClick.map { event.timestamp - $0 <= 0.4 } ?? false
        lastClick = open ? nil : event.timestamp
        onClick?(open)
    }
}

private final class DesktopGesturePicture: NSView {
    var rectangle = CGRect.zero
    var frames: [CGRect] = []
    var warnings: [CGRect] = []
    var snaps: [(CGRect, String)] = []
    var guides: [CGRect] = []
    var fill = true
    var caption: (String, CGPoint)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        let palette = DesktopDesign(effectiveAppearance)
        let color = fill ? palette.gold : NSColor.controlAccentColor
        for (frames, ink) in [(frames, color), (warnings, palette.attention)] {
            ink.setStroke()
            for frame in frames {
                let line = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
                line.lineWidth = 2
                line.stroke()
            }
        }
        if fill {
            color.withAlphaComponent(0.16).setFill()
            rectangle.fill()
        }
        if !rectangle.isEmpty {
            color.setStroke()
            NSBezierPath(rect: rectangle.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        palette.gold.setFill()
        for guide in guides { guide.fill() }
        func drawChip(_ label: String, at origin: CGPoint) {
            let attributes: [NSAttributedString.Key: Any] = [.font: DesktopFonts.text(14, weight: .semibold),
                                                             .foregroundColor: palette.goldText]
            let text = label as NSString
            let size = text.size(withAttributes: attributes)
            let x = max(8, min(origin.x, bounds.maxX - size.width - 16))
            let y = max(8, min(origin.y, bounds.maxY - size.height - 16))
            let plate = CGRect(x: x, y: y, width: size.width + 12, height: size.height + 8)
            palette.card.setFill()
            NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
            text.draw(at: CGPoint(x: x + 6, y: y + 4), withAttributes: attributes)
        }
        for (line, label) in snaps {
            palette.gold.setFill()
            line.fill()
            let end = line.width <= 3
                ? CGPoint(x: line.midX + 5, y: line.minY > 38 ? line.minY - 30 : line.maxY + 5)
                : CGPoint(x: line.maxX + 8, y: line.midY - 10)
            drawChip(label, at: end)
        }
        if let (label, pointer) = caption {
            drawChip(label, at: CGPoint(x: pointer.x + 18, y: pointer.y + 20))
        }
    }
}
