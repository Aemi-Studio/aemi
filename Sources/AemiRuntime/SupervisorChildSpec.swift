//
//  SupervisorChildSpec.swift
//  AemiRuntime
//
//  Child specification for an in-process ``Supervisor`` (OTP child_spec analog).
//

/// When a ``Supervisor`` should restart a child after its run closure returns or throws.
public enum ChildRestartPolicy: String, Sendable, Equatable, Hashable, Codable {
    /// Always restart (both on normal return and on thrown error).
    case permanent
    /// Restart only on abnormal exit (thrown error); a clean return stays stopped.
    case transient
    /// Never restart; remove after exit.
    case temporary
}

/// Declarative specification for one child managed by ``Supervisor``.
public struct SupervisorChildSpec: Sendable {
    /// Unique identifier within the supervisor.
    public let id: String
    /// Restart policy governing normal vs abnormal termination.
    public let restart: ChildRestartPolicy
    /// Initial backoff before restarting after a failure (doubles up to `maxBackoff`).
    public let initialBackoff: Duration
    /// Maximum backoff ceiling between restarts.
    public let maxBackoff: Duration
    /// Optional deadline to wait for cooperative cancellation during shutdown or restart before moving on.
    public let shutdownTimeout: Duration?
    /// Child work body; returning cleanly counts as normal exit, throwing counts as abnormal exit.
    public let run: @Sendable () async throws -> Void

    /// Creates a child specification.
    public init(
        id: String,
        restart: ChildRestartPolicy = .permanent,
        initialBackoff: Duration = .zero,
        maxBackoff: Duration = .seconds(5),
        shutdownTimeout: Duration? = nil,
        run: @escaping @Sendable () async throws -> Void
    ) {
        self.id = id
        self.restart = restart
        self.initialBackoff = max(.zero, initialBackoff)
        self.maxBackoff = max(self.initialBackoff, maxBackoff)
        self.shutdownTimeout = shutdownTimeout.map { max(.zero, $0) }
        self.run = run
    }
}
