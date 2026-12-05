#if os(macOS) || os(Linux)
    public import AemiRuntime

    /// Declarative process-group specifications, environment policies, and live status types for
    /// ``ProcessSupervisor``.
    extension ProcessSupervisor {
        /// Which environment variables a supervised child inherits from the parent process.
        public enum EnvironmentPolicy: Sendable, Hashable, Codable {
            /// Retains only safe baseline variables (`PATH`, `HOME`, `USER`, `LOGNAME`, `LANG`,
            /// `LC_ALL`, `LC_CTYPE`, `LC_MESSAGES`, `TMPDIR`, `TERM`).
            case scrubbed
            /// Retains baseline variables plus `extra` allowlisted keys.
            case scrubbedAdding(Set<String>)
            /// Inherits the full parent environment (before applying `Spec/environment` overrides).
            case inherit

            /// Default safe allowlist used by ``scrubbed`` and ``scrubbedAdding(_:)``.
            public static let defaultAllowedKeys: Set<String> = [
                "PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES",
                "TMPDIR", "TERM"
            ]
        }

        /// Standard I/O handling for supervised child processes.
        public enum IOHandling: String, Sendable, Hashable, Codable {
            /// Inherit the supervisor's stdout and stderr descriptors.
            case inherit
            /// Discard child stdout and stderr (`/dev/null`).
            case discard
        }

        /// Declarative specification for one supervised process group (1 or more replicas).
        public struct Spec: Sendable, Hashable, Codable {
            /// Unique logical group name.
            public var name: String
            /// Absolute path to the executable binary.
            public var executable: String
            /// Command-line arguments passed to each replica.
            public var arguments: [String]
            /// Optional working directory for each replica.
            public var workingDirectory: String?
            /// Additional environment overrides merged on top of `environmentPolicy`.
            public var environment: [String: String]
            /// Environment inheritance policy (default ``EnvironmentPolicy/scrubbed``).
            public var environmentPolicy: EnvironmentPolicy
            /// Number of replicas to supervise concurrently (minimum 1).
            public var instances: Int
            /// Optional environment variable set to `basePort + replicaIndex` for each replica.
            public var portEnvVar: String?
            /// Base TCP port for replica `0` when `portEnvVar` is set.
            public var basePort: UInt16?
            /// Initial crash-restart backoff in seconds.
            public var restartBackoffSeconds: Double
            /// Maximum exponential crash-restart backoff in seconds.
            public var maxRestartBackoffSeconds: Double
            /// Seconds between `SIGTERM` and `SIGKILL` during graceful shutdown.
            public var shutdownGraceSeconds: Double
            /// Standard output/error handling (default ``IOHandling/inherit``).
            public var io: IOHandling
            /// Optional OTP sliding-window restart intensity budget (Armstrong 2003 §4.5).
            ///
            /// When set and exceeded, the group stops respawning and transitions to escalated state
            /// instead of crash-looping indefinitely.
            public var restartIntensity: RestartIntensity?

            /// Creates a process group specification.
            public init(
                name: String,
                executable: String,
                arguments: [String] = [],
                workingDirectory: String? = nil,
                environment: [String: String] = [:],
                environmentPolicy: EnvironmentPolicy = .scrubbed,
                instances: Int = 1,
                portEnvVar: String? = nil,
                basePort: UInt16? = nil,
                restartBackoffSeconds: Double = 0.5,
                maxRestartBackoffSeconds: Double = 30,
                shutdownGraceSeconds: Double = 5,
                io: IOHandling = .inherit,
                restartIntensity: RestartIntensity? = nil
            ) {
                self.name = name
                self.executable = executable
                self.arguments = arguments
                self.workingDirectory = workingDirectory
                self.environment = environment
                self.environmentPolicy = environmentPolicy
                self.instances = max(1, instances)
                self.portEnvVar = portEnvVar
                self.basePort = basePort
                self.restartBackoffSeconds = restartBackoffSeconds
                self.maxRestartBackoffSeconds = maxRestartBackoffSeconds
                self.shutdownGraceSeconds = shutdownGraceSeconds
                self.io = io
                self.restartIntensity = restartIntensity
            }
        }

        /// Live status and resource usage snapshot for one supervised replica.
        public struct InstanceStatus: Sendable, Equatable {
            /// Group name.
            public let name: String
            /// Zero-based replica index (`0 ..< instances`).
            public let index: Int
            /// Live OS process identifier (also its POSIX session ID), or `nil` while stopped/backing off.
            public let pid: Int32?
            /// Whether the replica is currently running.
            public let running: Bool
            /// Cumulative crash-restart count.
            public let restarts: Int
            /// Live resource usage sampled via ``ProcessTable/usage(of:)`` when running.
            public let usage: ProcessTable.Usage?
            /// Whether this group has tripped its OTP `RestartIntensity` budget and stopped respawning.
            public let escalated: Bool

            /// Creates a status snapshot.
            public init(
                name: String,
                index: Int,
                pid: Int32?,
                running: Bool,
                restarts: Int,
                usage: ProcessTable.Usage? = nil,
                escalated: Bool = false
            ) {
                self.name = name
                self.index = index
                self.pid = pid
                self.running = running
                self.restarts = restarts
                self.usage = usage
                self.escalated = escalated
            }
        }
    }
#endif
