import CoreGraphics
import RichDesktopCore

enum WindowEdge: CaseIterable {
    case left, right, top, bottom

    var acrossWidth: Bool { self == .left || self == .right }
    var leading: Bool { self == .left || self == .top }
    var opposite: Self {
        switch self {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        }
    }

    func at(_ frame: CGRect) -> CGFloat {
        switch self {
        case .left: return frame.minX
        case .right: return frame.maxX
        case .top: return frame.minY
        case .bottom: return frame.maxY
        }
    }

    func span(_ frame: CGRect) -> ClosedRange<CGFloat> {
        acrossWidth ? frame.minY...frame.maxY : frame.minX...frame.maxX
    }

    func length(of frame: CGRect) -> CGFloat {
        acrossWidth ? frame.width : frame.height
    }

    func delta(_ point: CGPoint) -> CGFloat { acrossWidth ? point.x : point.y }
    func oppositeAxis(at point: CGPoint) -> CGFloat { acrossWidth ? point.y : point.x }

    func line(at value: CGFloat, along span: ClosedRange<CGFloat>) -> CGRect {
        let length = span.upperBound - span.lowerBound
        return acrossWidth ? CGRect(x: value - 1.5, y: span.lowerBound, width: 3, height: length)
            : CGRect(x: span.lowerBound, y: value - 1.5, width: length, height: 3)
    }

    func line(in frame: CGRect) -> CGRect { line(at: at(frame), along: span(frame)) }

    func resize(_ frame: CGRect, by delta: CGFloat) -> CGRect {
        var result = frame
        if acrossWidth {
            if leading { result.origin.x += delta; result.size.width -= delta }
            else { result.size.width += delta }
        } else {
            if leading { result.origin.y += delta; result.size.height -= delta }
            else { result.size.height += delta }
        }
        return result
    }

    func isBeside(_ first: CGRect, _ second: CGRect) -> Bool {
        let a = span(first), b = span(second)
        return min(a.upperBound, b.upperBound) > max(a.lowerBound, b.lowerBound)
    }
}

/// WindowServer order is front to back. Invisible windows and windows on
/// another display cannot take a drag. The dragged frame must not hide peers
/// from its own gesture as it travels over them.
func exposedWindowEdges(in stack: [WindowOrderEntry], on display: CGRect,
                        excluding: Set<CGWindowID>) -> [WindowOrderEntry] {
    var covered: [CGRect] = []
    var exposed: [WindowOrderEntry] = []
    for row in stack where !excluding.contains(row.number) && row.frame.intersects(display) {
        let area = row.frame.intersection(display)
        if !CanvasGeometry.uncovered(area, by: covered).isEmpty,
           display.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)) {
            exposed.append(row)
        }
        covered.append(area)
    }
    return exposed
}

struct WindowMagnet {
    enum Kind: Int { case flush, size, line }

    struct Snap: Equatable {
        let edge: WindowEdge
        let value: CGFloat
        let kind: Kind
        let target: WindowOrderEntry?
        let screenEdge: String

        func label(name: String?) -> String {
            let name = name ?? screenEdge
            switch kind {
            case .flush: return "Flush with " + name
            case .line: return "In line with " + name
            case .size: return (edge.acrossWidth ? "Same width as " : "Same height as ") + name
            }
        }

        func guides(in frame: CGRect) -> [CGRect] {
            let moving = edge.span(frame)
            guard let other = target?.frame else { return [edge.line(at: value, along: moving)] }
            let peer = edge.span(other)
            switch kind {
            case .flush:
                guard edge.isBeside(frame, other) else { return [] }
                return [edge.line(at: value, along: max(moving.lowerBound, peer.lowerBound)...min(moving.upperBound, peer.upperBound))]
            case .line:
                return [edge.line(at: value, along: min(moving.lowerBound, peer.lowerBound)...max(moving.upperBound, peer.upperBound))]
            case .size:
                let across: WindowEdge = edge.acrossWidth ? .top : .left
                let middle = edge.acrossWidth ? other.midY : other.midX
                return [edge.line(at: value, along: moving), across.line(at: middle, along: across.span(other))]
            }
        }
    }

    private var width: Snap?
    private var height: Snap?
    var snaps: [Snap] { [width, height].compactMap { $0 } }

    mutating func moving(_ frame: CGRect, beside peers: [WindowOrderEntry], inside safe: CGRect,
                         screen: CGRect) -> CGRect {
        width = Self.pick([.left, .right], frame, prev: width, peers: peers, safe: safe, screen: screen)
        height = Self.pick([.top, .bottom], frame, prev: height, peers: peers, safe: safe, screen: screen)
        return frame.offsetBy(dx: width.map { $0.value - $0.edge.at(frame) } ?? 0,
                              dy: height.map { $0.value - $0.edge.at(frame) } ?? 0)
    }

    mutating func resizing(_ frame: CGRect, edges: [WindowEdge], beside peers: [WindowOrderEntry],
                           inside safe: CGRect, screen: CGRect,
                           allows: (WindowEdge, CGFloat) -> Bool) -> CGRect {
        width = Self.pick(edges.filter(\.acrossWidth), frame, prev: width, peers: peers, safe: safe,
                          screen: screen, resizing: true, allows: allows)
        height = Self.pick(edges.filter { !$0.acrossWidth }, frame, prev: height, peers: peers, safe: safe,
                           screen: screen, resizing: true, allows: allows)
        return snaps.reduce(frame) { result, snap in
            snap.edge.resize(result, by: snap.value - snap.edge.at(frame))
        }
    }

    private static func pick(_ edges: [WindowEdge], _ frame: CGRect, prev: Snap?, peers: [WindowOrderEntry],
                             safe: CGRect, screen: CGRect, resizing: Bool = false,
                             allows: (WindowEdge, CGFloat) -> Bool = { _, _ in true }) -> Snap? {
        var held: Snap?
        var nearest: (snap: Snap, distance: CGFloat, gap: CGFloat)?
        for edge in edges {
            func offer(_ value: CGFloat, _ kind: Kind, _ target: WindowOrderEntry?, _ gap: CGFloat,
                       _ screenEdge: String = "") {
                let candidate = Snap(edge: edge, value: value, kind: kind, target: target, screenEdge: screenEdge)
                let distance = abs(value - edge.at(frame))
                guard distance <= (candidate == prev ? 14 : 10), allows(edge, value) else { return }
                if candidate == prev {
                    held = candidate
                    return
                }
                if let best = nearest, (distance, kind.rawValue, gap) >= (best.distance, best.snap.kind.rawValue, best.gap) { return }
                nearest = (candidate, distance, gap)
            }
            let label: String
            switch edge {
            case .top: label = "the menu bar"
            case .left where safe.minX > screen.minX,
                 .right where safe.maxX < screen.maxX,
                 .bottom where safe.maxY < screen.maxY: label = "the Dock"
            default: label = "the edge of the screen"
            }
            offer(edge.at(safe), .flush, nil, 0, label)
            for peer in peers {
                let other = peer.frame
                let gap = hypot(max(0, other.minX - frame.maxX, frame.minX - other.maxX),
                                max(0, other.minY - frame.maxY, frame.minY - other.maxY))
                if edge.isBeside(frame, other) {
                    offer(edge.opposite.at(other), .flush, peer, gap)
                } else if gap <= 120 {
                    offer(edge.opposite.at(other), .line, peer, gap)
                }
                guard gap <= 120 else { continue }
                offer(edge.at(other), .line, peer, gap)
                if resizing {
                    let extent = edge.length(of: other)
                    offer(edge.opposite.at(frame) + (edge.leading ? -extent : extent), .size, peer, gap)
                }
            }
        }
        return held ?? nearest?.snap
    }
}

struct ConnectedWindowLine {
    private static let spacing: CGFloat = 8

    struct Member {
        let row: WindowOrderEntry
        let edge: WindowEdge
    }

    let members: [Member]

    static func grab(at point: CGPoint, in stack: [WindowOrderEntry], on display: CGRect,
                     eligible: (WindowOrderEntry) -> Bool) -> Member? {
        // The first window that paints inside the gap hides any seams behind it.
        let exposed = stack.prefix { row in
            let frame = row.frame
            return !(point.x > frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y < frame.maxY)
        }.filter { $0.frame.intersects(display) && eligible($0) }
        var closest: (Member, CGFloat)?
        for row in exposed {
            for edge in WindowEdge.allCases {
                let axis = edge.delta(point)
                let along = edge.oppositeAxis(at: point)
                let border = edge.at(row.frame)
                let distance = edge.leading ? border - axis : axis - border
                guard (0...(spacing + 0.5)).contains(distance), edge.span(row.frame).contains(along),
                      closest.map({ distance < $0.1 }) != false else { continue }
                let opposite = edge.opposite
                let hasNeighbor = exposed.contains { peer in
                    guard peer.number != row.number, opposite.span(peer.frame).contains(along),
                          edge.isBeside(row.frame, peer.frame) else { return false }
                    let other = opposite.at(peer.frame)
                    let gap = edge.leading ? border - other : other - border
                    return gap >= distance && gap <= spacing + 0.5
                }
                if hasNeighbor { closest = (Member(row: row, edge: edge), distance) }
            }
        }
        return closest?.0
    }

    init(source: WindowOrderEntry, edge: WindowEdge, peers: [WindowOrderEntry], tolerance: CGFloat) {
        var members = [Member(row: source, edge: edge)]
        var seen = Set([source.number])
        var next = 0
        while next < members.count {
            let member = members[next]
            let side = member.edge
            let opposite = side.opposite
            for row in peers where !seen.contains(row.number) && side.isBeside(member.row.frame, row.frame) {
                let difference = opposite.at(row.frame) - side.at(member.row.frame)
                let gap = side.leading ? -difference : difference
                if (-tolerance...(Self.spacing + tolerance)).contains(gap) {
                    members.append(Member(row: row, edge: opposite))
                    seen.insert(row.number)
                }
            }
            next += 1
        }
        self.members = members
    }

    func limit(_ delta: CGFloat, minimum: (CGWindowID) -> CGSize) -> (CGFloat, Member?) {
        var result = delta
        var stopped: Member?
        for member in members where member.edge.leading == (delta > 0) {
            let edge = member.edge
            let size = minimum(member.row.number)
            let limit = edge.acrossWidth ? size.width : size.height
            let room = max(0, edge.length(of: member.row.frame) - limit)
            if abs(result) >= room {
                result = (edge.leading ? 1 : -1) * room
                stopped = member
            }
        }
        return (result, stopped)
    }
}

struct WindowEdgeResizePlan {
    static let compactMinimum = CGSize(width: 96, height: 96)
    static let compactPull: CGFloat = 14

    static func iconFrame(_ frame: CGRect, along edges: [WindowEdge]) -> CGRect {
        edges.reduce(frame) { result, edge in
            let limit = edge.acrossWidth ? compactMinimum.width : compactMinimum.height
            let growth = max(0, limit - edge.length(of: result))
            return edge.resize(result, by: edge.leading ? -growth : growth)
        }
    }

    let source: WindowOrderEntry
    let lines: [ConnectedWindowLine]

    struct Result {
        var frames: [CGWindowID: CGRect] = [:]
        var stopped: [ConnectedWindowLine.Member] = []
        var wantsCompact = Set<CGWindowID>()
    }

    func frames(toward proposed: CGRect, minimums: [CGWindowID: CGSize], canCompact: Bool,
                compact: Set<CGWindowID>) -> Result {
        var result = Result()
        for line in lines {
            guard let edge = line.members.first?.edge else { continue }
            let delta = edge.at(proposed) - edge.at(source.frame)
            let (adjusted, stopped) = line.limit(delta) { number in
                if compact.contains(number) { return Self.compactMinimum }
                guard let minSize = minimums[number] else { return .zero }
                if canCompact, let member = line.members.first(where: { $0.row.number == number }) {
                    let extent = edge.length(of: member.row.frame) + (member.edge.leading ? -delta : delta)
                    let smallest = edge.acrossWidth ? minSize.width : minSize.height
                    if extent < smallest - Self.compactPull { return Self.compactMinimum }
                }
                return minSize
            }
            if let stopped { result.stopped.append(stopped) }
            for member in line.members {
                let number = member.row.number
                result.frames[number] = member.edge.resize(result.frames[number] ?? member.row.frame, by: adjusted)
                if canCompact, let minimum = minimums[number] {
                    let native = edge.acrossWidth ? minimum.width : minimum.height
                    let icon = edge.acrossWidth ? Self.compactMinimum.width : Self.compactMinimum.height
                    let original = edge.length(of: member.row.frame)
                    let request = original + (member.edge.leading ? -delta : delta)
                    let actual = original + (member.edge.leading ? -adjusted : adjusted)
                    let hold = compact.contains(number) ? 0 : Self.compactPull
                    if request < original, request < native - hold, actual <= max(native - 1, icon) {
                        result.wantsCompact.insert(number)
                    }
                }
            }
        }
        return result
    }
}
