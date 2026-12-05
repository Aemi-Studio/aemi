//
//  SupervisorEvent.swift
//  AemiRuntime
//
//  Lifecycle events emitted by ``Supervisor`` to registered monitors (Erlang `erlang:monitor/2`
//  analog — observe child starts, exits, restarts, and intensity escalations without coupling).
//

/// Reason a supervised child exited one generation.
public enum ChildExitReason: Sendable, Equatable {
    /// The child returned normally without throwing.
    case normal
    /// The child threw an error (description captured for diagnostics).
    case failed(String)
    /// The child was terminated by its supervisor (shutdown or sibling strategy cascade).
    case cancelled
}

/// Observable lifecycle event emitted by ``Supervisor``.
public enum SupervisorEvent: Sendable, Equatable {
    /// Child `id` started generation `generation` (1-based).
    case started(id: String, generation: Int)
    /// Child `id` exited generation `generation` with `reason`.
    case exited(id: String, generation: Int, reason: ChildExitReason)
    /// Supervisor is restarting children `ids` according to its strategy.
    case restarting(trigger: String, ids: [String])
    /// Restart intensity was exceeded by `trigger`; supervisor shut down its subtree.
    case escalated(trigger: String, intensity: RestartIntensity)
    /// Supervisor finished shutting down all children cleanly.
    case stopped
}

/// Live snapshot of one child managed by ``Supervisor``.
public struct SupervisorChildStatus: Sendable, Equatable {
    /// Child identifier.
    public let id: String
    /// Restart policy.
    public let restart: ChildRestartPolicy
    /// Number of generations started so far.
    public let generation: Int
    /// Cumulative restarts performed for this child.
    public let restarts: Int
    /// Whether this child currently has an active running task.
    public let running: Bool

    /// Creates a child status snapshot.
    public init(
        id: String,
        restart: ChildRestartPolicy,
        generation: Int,
        restarts: Int,
        running: Bool
    ) {
        self.id = id
        self.restart = restart
        self.generation = generation
        self.restarts = restarts
        self.running = running
    }
}
