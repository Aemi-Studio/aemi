/// Hybrid Logical Clock (Kulkarni, Demirbas, Madappa, Avva & Leone, OPODIS 2014:
/// *Logical Physical Clocks and Consistent Snapshots in Globally Distributed Databases*).
///
/// Combines wall-clock physical milliseconds with a monotonic logical counter and deterministic
/// `nodeID` tie-breaker to provide a strict total causal ordering for local-first E2EE sync
/// (LWW-Element-Maps, Delta-CRDTs, Merkle Search Trees) while remaining close to wall time.
public struct HLCTimestamp: Hashable, Comparable, Sendable {
    /// Physical time component in milliseconds since Unix epoch.
    public let physicalMillis: Int64
    /// Monotonic sub-millisecond logical counter when multiple events share the same millisecond.
    public let logical: UInt16
    /// Stable node identifier breaking exact `(physicalMillis, logical)` ties across replicas.
    public let nodeID: UInt32

    public init(physicalMillis: Int64, logical: UInt16 = 0, nodeID: UInt32 = 0) {
        self.physicalMillis = physicalMillis
        self.logical = logical
        self.nodeID = nodeID
    }

    public static func < (lhs: HLCTimestamp, rhs: HLCTimestamp) -> Bool {
        if lhs.physicalMillis != rhs.physicalMillis { return lhs.physicalMillis < rhs.physicalMillis }
        if lhs.logical != rhs.logical { return lhs.logical < rhs.logical }
        return lhs.nodeID < rhs.nodeID
    }
}

/// Stateful Hybrid Logical Clock generator for one replica node.
public struct HybridLogicalClock: Sendable {
    public enum ClockError: Error, Equatable, Sendable {
        /// Remote timestamp exceeds `maxDriftMillis` ahead of local physical time.
        case excessiveDrift(driftMillis: Int64)
        /// Logical counter overflowed 65,535 events within the same physical millisecond.
        case logicalOverflow
    }

    public let nodeID: UInt32
    public let maxDriftMillis: Int64
    public private(set) var current: HLCTimestamp

    public init(nodeID: UInt32, initialPhysicalMillis: Int64 = 0, maxDriftMillis: Int64 = 60_000) {
        self.nodeID = nodeID
        self.maxDriftMillis = Swift.max(0, maxDriftMillis)
        self.current = HLCTimestamp(physicalMillis: initialPhysicalMillis, logical: 0, nodeID: nodeID)
    }

    /// Generates a strictly increasing causal timestamp for a local / outgoing event.
    public mutating func send(nowMillis: Int64) throws(ClockError) -> HLCTimestamp {
        let oldPhysical = current.physicalMillis
        let nextPhysical = Swift.max(oldPhysical, nowMillis)
        let nextLogical: UInt16
        if nextPhysical == oldPhysical {
            guard current.logical < UInt16.max else { throw .logicalOverflow }
            nextLogical = current.logical &+ 1
        } else {
            nextLogical = 0
        }
        let ts = HLCTimestamp(physicalMillis: nextPhysical, logical: nextLogical, nodeID: nodeID)
        current = ts
        return ts
    }

    /// Advances the local clock past both `nowMillis` and an incoming `remote` timestamp, rejecting
    /// remote clocks that drift more than `maxDriftMillis` into the future.
    public mutating func receive(remote: HLCTimestamp, nowMillis: Int64) throws(ClockError) -> HLCTimestamp {
        let drift = remote.physicalMillis - nowMillis
        if drift > maxDriftMillis {
            throw .excessiveDrift(driftMillis: drift)
        }
        let oldPhysical = current.physicalMillis
        let nextPhysical = Swift.max(Swift.max(oldPhysical, remote.physicalMillis), nowMillis)
        let nextLogical: UInt16
        if nextPhysical == oldPhysical && nextPhysical == remote.physicalMillis {
            let maxL = Swift.max(current.logical, remote.logical)
            guard maxL < UInt16.max else { throw .logicalOverflow }
            nextLogical = maxL &+ 1
        } else if nextPhysical == oldPhysical {
            guard current.logical < UInt16.max else { throw .logicalOverflow }
            nextLogical = current.logical &+ 1
        } else if nextPhysical == remote.physicalMillis {
            guard remote.logical < UInt16.max else { throw .logicalOverflow }
            nextLogical = remote.logical &+ 1
        } else {
            nextLogical = 0
        }
        let ts = HLCTimestamp(physicalMillis: nextPhysical, logical: nextLogical, nodeID: nodeID)
        current = ts
        return ts
    }
}
