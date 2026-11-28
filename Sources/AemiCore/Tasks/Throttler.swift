//
//  Throttler.swift
//  AemiCore
//
//  Created by Gigi on 15/02/25.
//

/// Runs operations one after another, at least `interval` apart: each waits, on the throttler's clock, until `interval`
/// has passed since the previous one ended.
///
/// Elapsed time is the clock's, monotonic by default, so changing the system time neither stalls nor rushes the next
/// operation; a test passes a test clock and advances it instead of waiting.
public actor Throttler<S, F> where S: Sendable, F: Error {
    public typealias Job = DependantTask<S, F>

    private var task: Job?
    private let interval: Duration
    private let elapsed: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    /// When the previous operation ended, on ``elapsed``'s scale; nil before the first.
    private var lastEnd: Duration?

    /// A throttler spacing operations `interval` apart on `clock`.
    public init(interval: Duration, clock: some Clock<Duration> = ContinuousClock()) where S == Void, F == Never {
        self.interval = interval
        let start = clock.now
        elapsed = { start.duration(to: clock.now) }
        sleep = { try await clock.sleep(for: $0) }
    }

    /// A throttler spacing operations `interval` seconds apart on a `ContinuousClock`.
    public init(interval: Double) where S == Void, F == Never {
        self.init(interval: .seconds(interval))
    }

    public func callAsFunction(_ operation: @escaping Job.Operation) async -> Job? where S == Void, F == Never {
        if let task = await task?.last() {
            self.task = await task.attach { [weak self] in
                guard let self else { return }
                await delayIfNeeded()
                operation()
                await updateLastExecutionEndTime()
            }
        } else {
            task = Job { [weak self] in
                guard let self else { return }
                await delayIfNeeded()
                operation()
                await updateLastExecutionEndTime()
            }
        }
        return task
    }

    public func callAsFunction(_ operation: @escaping Job.AsyncOperation) async -> Job? where S == Void, F == Never {
        if let task = await task?.last() {
            self.task = await task.attach { [weak self] in
                guard let self else { return }
                await delayIfNeeded()
                await operation()
                await updateLastExecutionEndTime()
            }
        } else {
            task = Job { [weak self] in
                guard let self else { return }
                await delayIfNeeded()
                await operation()
                await updateLastExecutionEndTime()
            }
        }
        return task
    }
}

extension Throttler {
    private func delayIfNeeded() async {
        guard let lastEnd else { return }
        let wait = interval - (elapsed() - lastEnd)
        if wait > .zero {
            try? await sleep(wait)
        }
    }

    private func updateLastExecutionEndTime() async {
        lastEnd = elapsed()
    }
}
