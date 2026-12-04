/// Pointer callbacks precede the queued drag work. A late hit test must never
/// take Escape after mouse-up or during a different press. Only a key already
/// held at release can still belong to the old gesture.
public struct DockCancel {
    public enum Delivery { case pass, consume, cancel }
    public private(set) var press: UInt64?
    public private(set) var owner: UInt64?
    public private(set) var held = false

    public init() {}

    public mutating func pointer(_ timestamp: UInt64?) { press = timestamp }

    public mutating func engage(_ timestamp: UInt64) -> Bool {
        guard timestamp == press, owner == nil, !held else { return false }
        owner = timestamp
        return true
    }

    public mutating func finish() { owner = nil }

    public mutating func escape(down: Bool, repeating: Bool) -> Delivery {
        if !down {
            guard held else { return .pass }
            held = false
            return .consume
        }
        if repeating { return held ? .consume : .pass }
        // A fresh down proves a previous release was lost. Never eat a new
        // app press just because the preceding gesture owed a release.
        held = owner != nil && owner == press
        return held ? .cancel : .pass
    }
}
