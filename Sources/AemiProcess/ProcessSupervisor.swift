#if os(macOS) || os(Linux)
    public import AemiRuntime
    internal import Subprocess
    internal import Synchronization

    #if canImport(System)
        internal import System
    #elseif canImport(SystemPackage)
        internal import SystemPackage
    #endif

    #if canImport(Darwin)
        internal import Darwin
    #elseif canImport(Glibc)
        internal import Glibc
    #elseif canImport(Musl)
        internal import Musl
    #endif

    /// Multi-instance, session-isolated child process supervisor backed by `swiftlang/swift-subprocess`
    /// and ``ProcessTable`` (ADR 0028).
    ///
    /// Guarantees compared to raw `Foundation.Process`:
    /// - **Session isolation (`createSession = true`)**: each replica leads its own POSIX session with
    ///   `POSIX_SPAWN_SETSIGDEF` and `CLOEXEC_DEFAULT` (no leaked file descriptors, no inherited signal
    ///   masks).
    /// - **Descendant & orphan reaping**: graceful teardown (`SIGTERM` -> `shutdownGrace` -> `SIGKILL`)
    ///   followed by ``ProcessTable`` session + unique environment-token sweep so grandchildren that left
    ///   their process group are never left orphaned.
    /// - **Scrubbed-by-default environment**: drops inherited secrets (`GITHUB_TOKEN`, `DYLD_*`, etc.)
    ///   unless explicitly opted into `.inherit` or `.scrubbedAdding(...)`.
    /// - **Live reconciliation (`reconcile(to:)`)**: unchanged groups keep running untouched (zero
    ///   downtime); added/modified/removed groups are cleanly started or drained.
    public actor ProcessSupervisor {
        private struct ManagedGroup {
            let generation: UInt64
            var spec: Spec
            var tasks: [Task<Void, Never>]
            var activePIDs: [Int: Int32]
            var restartCounts: [Int: Int]
            var intensityTracker: RestartIntensityTracker?
            var escalated: Bool = false
        }

        private var groups: [String: ManagedGroup] = [:]
        private var stopping = false
        private var launchSequence: UInt64 = 0
        private var nextGeneration: UInt64 = 1
        private let log: @Sendable (String) -> Void
        private let taskProvider: any TaskProvider
        private let now: MonotonicNanosecondsProvider
        private let onEscalation: (@Sendable (String, RestartIntensity) async -> Void)?

        /// Creates a supervisor with injectable logging, `TaskProvider`, monotonic clock, and
        /// OTP restart-intensity escalation hook.
        public init(
            log: @escaping @Sendable (String) -> Void = { print($0) },
            taskProvider: any TaskProvider = LiveTaskProvider(),
            now: @escaping MonotonicNanosecondsProvider = LiveClock.monotonicNanoseconds,
            onEscalation: (@Sendable (String, RestartIntensity) async -> Void)? = nil
        ) {
            self.log = log
            self.taskProvider = taskProvider
            self.now = now
            self.onEscalation = onEscalation
        }

        /// Reconciles running process groups to match `specs`.
        ///
        /// Unchanged groups stay untouched; removed groups are gracefully drained and session-reaped.
        /// For modified groups that do not collide on fixed `basePort` bindings (or when a rolling
        /// `readinessCheck` is provided), starts the new generation first, waits for readiness, and
        /// only then drains the old generation (zero-downtime rolling replacement).
        public func reconcile(
            to specs: [Spec],
            readinessCheck: (@Sendable (Spec) async -> Bool)? = nil
        ) async {
            stopping = false
            let desired = Dictionary(uniqueKeysWithValues: specs.map { ($0.name, $0) })

            // 1. Stop groups removed from `specs`.
            for name in Array(groups.keys) where desired[name] == nil {
                await stopGroup(named: name)
            }

            // 2. Reconcile modified or new groups.
            for spec in specs {
                if let existing = groups[spec.name] {
                    guard existing.spec != spec else {
                        continue
                    }
                    let sameFixedPort =
                        existing.spec.portEnvVar != nil
                        && existing.spec.basePort != nil
                        && existing.spec.basePort == spec.basePort
                    if sameFixedPort {
                        // Same fixed non-SO_REUSEPORT port: must release port before rebinding.
                        await stopGroup(named: spec.name)
                        startGroup(spec)
                    } else {
                        // Zero-downtime rolling cutover: start replacement generation, verify
                        // readiness, then drain the previous generation's tasks. If readiness fails,
                        // roll back by stopping the replacement and keeping the previous generation.
                        let previousGroup = existing
                        startGroup(spec)
                        let ready = await readinessCheck?(spec) ?? true
                        if ready {
                            await cancelAndAwait(previousGroup.tasks)
                        } else {
                            log("aemi supervisor: readiness check failed for \(spec.name); rolling back")
                            let failedTasks = groups[spec.name]?.tasks ?? []
                            groups[spec.name] = previousGroup
                            await cancelAndAwait(failedTasks)
                        }
                    }
                } else {
                    startGroup(spec)
                }
            }
        }

        /// Returns a live status snapshot (including PID and `ProcessTable.Usage`) for every replica.
        public func statuses() -> [InstanceStatus] {
            var out: [InstanceStatus] = []
            for name in groups.keys.sorted() {
                guard let group = groups[name] else { continue }
                for idx in 0 ..< group.spec.instances {
                    let pid = group.activePIDs[idx]
                    let liveUsage = pid.flatMap { ProcessTable.usage(of: $0) }
                    out.append(
                        InstanceStatus(
                            name: name,
                            index: idx,
                            pid: pid,
                            running: pid != nil,
                            restarts: group.restartCounts[idx] ?? 0,
                            usage: liveUsage,
                            escalated: group.escalated
                        )
                    )
                }
            }
            return out
        }

        /// Gracefully stops every supervised process group and sweeps any remaining session orphans.
        public func stopAll() async {
            stopping = true
            let names = Array(groups.keys)
            for name in names {
                await stopGroup(named: name)
            }
        }

        private func startGroup(_ spec: Spec) {
            let generation = nextGeneration
            nextGeneration &+= 1
            var tasks: [Task<Void, Never>] = []
            for idx in 0 ..< spec.instances {
                let task: Task<Void, Never> = taskProvider.task { [weak self] in
                    await self?.superviseLoop(spec: spec, generation: generation, index: idx)
                }
                tasks.append(task)
            }
            groups[spec.name] = ManagedGroup(
                generation: generation,
                spec: spec,
                tasks: tasks,
                activePIDs: [:],
                restartCounts: [:],
                intensityTracker: spec.restartIntensity.map(RestartIntensityTracker.init)
            )
        }

        private func stopGroup(named name: String) async {
            guard let group = groups.removeValue(forKey: name) else { return }
            await cancelAndAwait(group.tasks)
        }

        private func cancelAndAwait(_ tasks: [Task<Void, Never>]) async {
            for task in tasks { task.cancel() }
            for task in tasks { await task.value }
        }

        private func nextLaunchToken(name: String, index: Int) -> String {
            launchSequence &+= 1
            return "AEMI_SUPERVISOR_TOKEN=\(getpid())-\(name)-\(index)-\(launchSequence)"
        }

        private func superviseLoop(spec: Spec, generation: UInt64, index: Int) async {
            var backoff = max(0.1, spec.restartBackoffSeconds)
            let maxBackoff = max(backoff, spec.maxRestartBackoffSeconds)
            while !Task.isCancelled, !stopping {
                let token = nextLaunchToken(name: spec.name, index: index)
                let startTime = ContinuousClock.now
                let since = Self.microsecondsSince1970() - 1_000_000
                let launchedPID = Mutex<Int32?>(nil)
                let exitNote = await runOneReplica(
                    spec: spec,
                    generation: generation,
                    index: index,
                    token: token,
                    launchedPID: launchedPID
                )
                let pid = launchedPID.withLock(\.self) ?? groups[spec.name]?.activePIDs[index]
                clearPID(name: spec.name, generation: generation, index: index)
                let reaped = await Self.sweepOrphans(session: pid, token: token, since: since)
                if !reaped.isEmpty {
                    log("aemi supervisor: reaped \(reaped.count) orphan(s) of \(spec.name)[\(index)]")
                }
                if Task.isCancelled || stopping { break }
                if !recordCrashAndCheckIntensity(name: spec.name, generation: generation) {
                    log("aemi supervisor: \(spec.name)[\(index)] exceeded restart intensity; escalating")
                    if let intensity = spec.restartIntensity, let onEscalation {
                        await onEscalation(spec.name, intensity)
                    }
                    break
                }
                if ContinuousClock.now - startTime > .seconds(10) {
                    backoff = max(0.1, spec.restartBackoffSeconds)
                }
                incrementRestart(name: spec.name, generation: generation, index: index)
                log("aemi supervisor: \(spec.name)[\(index)] \(exitNote); restarting in \(backoff)s")
                try? await Task.sleep(for: .milliseconds(Int(backoff * 1_000)))
                backoff = min(maxBackoff, backoff * 2)
            }
        }

        private nonisolated func runOneReplica(
            spec: Spec,
            generation: UInt64,
            index: Int,
            token: String,
            launchedPID: borrowing Mutex<Int32?>
        ) async -> String {
            guard spec.executable.hasPrefix("/") else {
                return "rejected non-absolute executable '\(spec.executable)'"
            }
            let config = Self.buildConfiguration(spec: spec, index: index, token: token)
            let result: (status: TerminationStatus, pid: Int32)
            do {
                switch spec.io {
                    case .inherit:
                        let r = try await Subprocess.run(
                            config,
                            input: .none,
                            output: .fileDescriptor(.standardOutput, closeAfterSpawningProcess: false),
                            error: .fileDescriptor(.standardError, closeAfterSpawningProcess: false)
                        ) { execution in
                            let pid = execution.processIdentifier.value
                            launchedPID.withLock { $0 = pid }
                            await self.recordPID(pid, name: spec.name, generation: generation, index: index)
                            self.log("aemi supervisor: started \(spec.name)[\(index)] pid=\(pid)")
                        }
                        result = (r.terminationStatus, r.processIdentifier.value)
                    case .discard:
                        let r = try await Subprocess.run(
                            config,
                            input: .none,
                            output: .discarded,
                            error: .discarded
                        ) { execution in
                            let pid = execution.processIdentifier.value
                            launchedPID.withLock { $0 = pid }
                            await self.recordPID(pid, name: spec.name, generation: generation, index: index)
                            self.log("aemi supervisor: started \(spec.name)[\(index)] pid=\(pid)")
                        }
                        result = (r.terminationStatus, r.processIdentifier.value)
                }
                launchedPID.withLock { $0 = result.pid }
                switch result.status {
                    case .exited(let code):
                        return "exited (\(code))"
                    case .signaled(let sig):
                        return "terminated by signal \(sig)"
                }
            } catch {
                return "launch failed: \(error)"
            }
        }

        private func recordPID(_ pid: Int32, name: String, generation: UInt64, index: Int) {
            guard groups[name]?.generation == generation else { return }
            groups[name]?.activePIDs[index] = pid
        }

        private func clearPID(name: String, generation: UInt64, index: Int) {
            guard groups[name]?.generation == generation else { return }
            groups[name]?.activePIDs.removeValue(forKey: index)
        }

        private func incrementRestart(name: String, generation: UInt64, index: Int) {
            guard groups[name]?.generation == generation else { return }
            groups[name]?.restartCounts[index, default: 0] += 1
        }

        private func recordCrashAndCheckIntensity(name: String, generation: UInt64) -> Bool {
            guard var group = groups[name], group.generation == generation else {
                return false
            }
            guard var tracker = group.intensityTracker else {
                return true
            }
            let allowed = tracker.recordCrash(at: now())
            group.intensityTracker = tracker
            if !allowed {
                group.escalated = true
                for task in group.tasks { task.cancel() }
            }
            groups[name] = group
            return allowed
        }
    }
#endif
