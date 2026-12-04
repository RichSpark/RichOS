import Foundation

public struct WheelNavigation: Sendable {
    public enum Direction: Equatable, Sendable {
        case up, down
    }

    public enum Units: Sendable {
        case lines, points
    }

    public enum Phase: Sendable {
        case direct, momentum, momentumEnded
    }

    public enum Handoff: Equatable, Sendable {
        case ready, waitingForQuiet, showPreview
    }

    public var lineThreshold: Double
    public var pointThreshold: Double

    private var latchedDirection: Direction?
    private static let quietInterval = 0.22
    private var lastInput: TimeInterval?
    private var lastDelivery: TimeInterval?
    private var stepTime: TimeInterval?
    private var deltas: [(time: TimeInterval, amount: Double)] = []

    public init(lineThreshold: Double = 2, pointThreshold: Double = 24) {
        self.lineThreshold = lineThreshold
        self.pointThreshold = pointThreshold
    }

    /// Positive deltas mean up. Feed events only from RichDesktop-owned scroll surfaces.
    public mutating func scroll(_ delta: Double, units: Units, phase: Phase, at now: TimeInterval,
                                deliveredAt delivery: TimeInterval? = nil) -> Direction? {
        if phase == .momentumEnded {
            reset()
            return nil
        }
        guard delta.isFinite, delta != 0, now.isFinite else { return nil }
        // Showing a canvas can delay delivery of the rest of the same spin.
        // Group by input time. Keep app input protected until delivery goes quiet.
        if let lastInput, now - lastInput >= Self.quietInterval { reset() }
        if phase == .momentum {
            if latchedDirection != nil {
                lastInput = now
                lastDelivery = delivery ?? now
            }
            return nil
        }

        let threshold = units == .lines ? lineThreshold : pointThreshold
        guard threshold.isFinite, threshold > 0 else { return nil }
        lastInput = now
        lastDelivery = delivery ?? now
        let direction: Direction = delta > 0 ? .up : .down
        if direction == latchedDirection {
            deltas.removeAll(keepingCapacity: true)
            return nil
        }
        if let last = deltas.last, (last.amount > 0) != (delta > 0) {
            deltas.removeAll(keepingCapacity: true)
        }
        deltas.removeAll { now - $0.time > 0.35 }
        deltas.append((now, delta / threshold))
        guard abs(deltas.reduce(0) { $0 + $1.amount }) >= 1 else { return nil }

        latchedDirection = direction
        stepTime = delivery ?? now
        deltas.removeAll(keepingCapacity: true)
        return direction
    }

    public func handoff(at now: TimeInterval) -> Handoff {
        guard let stepTime, let lastDelivery, now - lastDelivery < Self.quietInterval else { return .ready }
        return now - stepTime >= 3 ? .showPreview : .waitingForQuiet
    }

    public mutating func reset() {
        latchedDirection = nil
        stepTime = nil
        lastInput = nil
        lastDelivery = nil
        deltas.removeAll(keepingCapacity: true)
    }
}
