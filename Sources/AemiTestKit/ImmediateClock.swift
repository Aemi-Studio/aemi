import AemiKernel

/// A `Clock` whose `sleep` calls return immediately without waiting.
///
/// Time still advances monotonically to each requested deadline so duration assertions remain
/// deterministic, and task cancellation is checked both before and after yielding.
public final class ImmediateClock: Clock, Sendable {
    public typealias Instant = TestClock.Instant
    public typealias Duration = Swift.Duration

    private let offset: Lock<Swift.Duration>

    /// The smallest representable duration step (`.zero`).
    public var minimumResolution: Swift.Duration { .zero }

    /// The clock's current logical instant.
    public var now: Instant {
        offset.withLock { Instant(offset: $0) }
    }

    /// Creates a clock starting at `now`.
    public init(now: Instant = Instant()) {
        self.offset = Lock(now.offset)
    }

    /// Advances `now` to `deadline` (if later than the current instant), yields once, and honors cancellation.
    public func sleep(until deadline: Instant, tolerance: Swift.Duration? = nil) async throws {
        try Task.checkCancellation()
        offset.withLock { current in
            if deadline.offset > current {
                current = deadline.offset
            }
        }
        await Task.yield()
        try Task.checkCancellation()
    }
}
