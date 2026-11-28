/// Thrown by ``withTimeLimit(_:clock:_:)`` when the limit passed before the operation ended.
public struct TimeLimitExceeded: Error, Sendable, Equatable, CustomStringConvertible {
    public init() {}

    public var description: String { "the time limit passed" }
}

/// Runs `operation` with a time limit on `clock`: what it returns, or ``TimeLimitExceeded`` once `limit` has passed.
///
/// The operation and the limit race in a task group; the loser is cancelled, and the group waits for it, so the
/// operation must end when cancelled. The limit is the clock's sleep: on a test clock it is a sleeper the test advances
/// past, so a timeout is tested without waiting for it.
///
/// A cancelled caller is not a lapsed limit: the operation is cancelled with it and its own outcome (often a
/// `CancellationError`) is what comes back, never ``TimeLimitExceeded``.
///
/// ```swift
/// let reply = try await withTimeLimit(.seconds(5), clock: clock) { try await connection.answer(id) }
/// ```
///
/// - Parameters:
///   - limit: How long the operation has, on `clock`.
///   - clock: The clock the limit runs on.
///   - operation: The work; it must end when cancelled.
/// - Returns: What `operation` returned.
/// - Throws: ``TimeLimitExceeded`` when the limit came first; otherwise what `operation` threw.
public func withTimeLimit<Value: Sendable, C: Clock>(
    _ limit: C.Duration,
    clock: C,
    _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: TimeLimitLap<Value>.self) { group in
        group.addTask { .finished(try await operation()) }
        group.addTask {
            do {
                try await clock.sleep(for: limit)
            } catch {
                return .abandoned
            }
            return .lapsed
        }
        defer { group.cancelAll() }
        while let lap = try await group.next() {
            switch lap {
                case .finished(let value): return value
                case .lapsed: throw TimeLimitExceeded()
                // The limit's sleep was cancelled, so the caller was: the operation's own end is the answer.
                case .abandoned: continue
            }
        }
        throw CancellationError()
    }
}

/// ``withTimeLimit(_:clock:_:)`` on a `ContinuousClock`.
public func withTimeLimit<Value: Sendable>(
    _ limit: Duration,
    _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withTimeLimit(limit, clock: ContinuousClock(), operation)
}

/// What ended first in ``withTimeLimit(_:clock:_:)``'s race.
private enum TimeLimitLap<Value: Sendable>: Sendable {
    case finished(Value)
    case lapsed
    case abandoned
}
