/// A fixed-window monotonic rate budget built on ``RollingWindow``.
///
/// Tracks per-window event counts against a hard ceiling (`limit`) over a rolling monotonic
/// interval so DoS / flood defenses (HTTP/2 Rapid Reset & MadeYouReset, HTTP/3 control-frame
/// floods, QUIC transport control/invalid-packet floods) share one deterministic, clock-injected
/// implementation with saturating arithmetic.
public struct RollingRateBudget: Sendable, Equatable {
    private var window: RollingWindow
    /// Maximum allowed charges within a single interval.
    public let limit: Int
    /// Charges accumulated in the current window.
    public private(set) var count: Int = 0

    /// Creates a rate budget permitting at most `limit` charges per `interval` nanoseconds.
    public init(limit: Int, interval: MonotonicNanoseconds, start: MonotonicNanoseconds) {
        self.limit = max(0, limit)
        self.window = RollingWindow(start: start, interval: interval)
    }

    /// Decays the counter if `now` has crossed into a new window.
    public mutating func decayIfElapsed(at now: MonotonicNanoseconds) {
        if window.rolledOver(at: now) {
            count = 0
        }
    }

    /// Charges `amount` (default `1`) against the current window and returns `true` iff the updated
    /// count stays within ``limit`` (`count <= limit`), or `false` once the flood budget is exceeded.
    @discardableResult
    public mutating func charge(_ amount: Int = 1, at now: MonotonicNanoseconds) -> Bool {
        decayIfElapsed(at: now)
        guard amount > 0 else { return count <= limit }
        let (updated, overflow) = count.addingReportingOverflow(amount)
        count = overflow ? Int.max : updated
        return count <= limit
    }
}
