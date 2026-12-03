//
//  CoDelQueue.swift
//  AemiRuntime
//
//  Controlled Delay (CoDel) Active Queue Management (Kathleen Nichols & Van Jacobson, ACM Queue
//  2012 / IETF RFC 8289). Sheds overload based on *minimum queue sojourn time* rather than static
//  queue length, keeping interactive latency low during traffic spikes while absorbing short bursts.
//

/// Controlled Delay (CoDel, RFC 8289) queue sojourn-time drop controller.
///
/// Feed each dequeued item's queueing delay `sojourn` and monotonic timestamp `now` into
/// ``shouldDrop(sojourn:at:)`` to decide whether to shed load under sustained queuing delay.
public struct CoDelController: Sendable, Equatable {
    /// Target standing queue delay (RFC 8289 default: 5 ms).
    public let target: Duration
    /// Sliding observation window (RFC 8289 default: 100 ms).
    public let interval: Duration

    private var firstAboveTime: Duration?
    private var dropNext: Duration = .zero
    private var dropCount: UInt64 = 0
    /// Whether the controller is currently in dropping state.
    public private(set) var isDropping: Bool = false

    public init(target: Duration = .milliseconds(5), interval: Duration = .milliseconds(100)) {
        self.target = target > .zero ? target : .milliseconds(1)
        self.interval = interval > .zero ? interval : .milliseconds(10)
    }

    /// Evaluates one dequeued item with queueing delay `sojourn` at monotonic instant `now`.
    /// Returns `true` when CoDel recommends dropping/shedding this item to drain standing queue delay.
    public mutating func shouldDrop(sojourn: Duration, at now: Duration) -> Bool {
        let okToDrop = evaluateSojourn(sojourn, at: now)
        if isDropping {
            if !okToDrop {
                isDropping = false
                return false
            }
            if now >= dropNext {
                dropCount &+= 1
                dropNext = controlLaw(from: dropNext)
                return true
            }
            return false
        } else if okToDrop {
            isDropping = true
            let delta = dropCount > 2 ? dropCount - 2 : 1
            dropCount = (now - dropNext) < interval ? delta : 1
            dropNext = controlLaw(from: now)
            return true
        }
        return false
    }

    private mutating func evaluateSojourn(_ sojourn: Duration, at now: Duration) -> Bool {
        if sojourn < target {
            firstAboveTime = nil
            return false
        }
        if let first = firstAboveTime {
            return (now - first) >= interval
        }
        firstAboveTime = now
        return false
    }

    /// RFC 8289 control law: `t + interval / sqrt(dropCount)`.
    private func controlLaw(from base: Duration) -> Duration {
        let c = Double(Swift.max(1, dropCount))
        let scale = 1.0 / c.squareRoot()
        let nanos = Double(interval.components.seconds) * 1e9 + Double(interval.components.attoseconds) * 1e-9
        let stepNanos = Int64(Swift.max(1.0, nanos * scale))
        return base + .nanoseconds(stepNanos)
    }
}
