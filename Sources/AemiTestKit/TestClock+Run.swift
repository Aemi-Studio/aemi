extension TestClock {
    /// Advances through every pending tracked sleeper until none remain, bounded by `advancementCap` passes.
    ///
    /// Yields after each pass so tasks woken by an earlier deadline can schedule follow-up sleeps before
    /// the next check. If sleepers are still pending after `advancementCap` passes (typically a self-rescheduling
    /// timer livelock), invokes `onCapExceeded(advancementCap)` and returns `false` with the remaining sleepers
    /// still parked.
    @discardableResult
    public func run(
        advancementCap: Int = 1000,
        onCapExceeded: @Sendable (Int) -> Void = { _ in }
    ) async -> Bool {
        var passes = 0
        while sleeperCount > 0 {
            passes += 1
            if passes > advancementCap {
                onCapExceeded(advancementCap)
                return false
            }
            runToLastSleeper()
            await Task.yield()
        }
        return true
    }
}
