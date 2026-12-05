#if os(macOS) || os(Linux)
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
            var spec: Spec
            var tasks: [Task<Void, Never>]
            var activePIDs: [Int: Int32]
            var restartCounts: [Int: Int]
        }

        private var groups: [String: ManagedGroup] = [:]
        private var stopping = false
        private var launchSequence: UInt64 = 0
        private let log: @Sendable (String) -> Void

        /// Creates a supervisor with an optional structured log callback.
        public init(log: @escaping @Sendable (String) -> Void = { print($0) }) {
            self.log = log
        }

        /// Reconciles running process groups to match `specs`.
        ///
        /// Unchanged groups stay untouched; removed or modified groups are gracefully drained and
        /// session-reaped; new or modified groups are started.
        public func reconcile(to specs: [Spec]) async {
            stopping = false
            let desired = Dictionary(uniqueKeysWithValues: specs.map { ($0.name, $0) })
            for (name, group) in groups where desired[name] != group.spec {
                await stopGroup(named: name)
            }
            for spec in specs where groups[spec.name] == nil {
                startGroup(spec)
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
                            usage: liveUsage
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
            var tasks: [Task<Void, Never>] = []
            for idx in 0 ..< spec.instances {
                let task = Task<Void, Never> { [weak self] in
                    await self?.superviseLoop(spec: spec, index: idx)
                }
                tasks.append(task)
            }
            groups[spec.name] = ManagedGroup(
                spec: spec,
                tasks: tasks,
                activePIDs: [:],
                restartCounts: [:]
            )
        }

        private func stopGroup(named name: String) async {
            guard let group = groups.removeValue(forKey: name) else { return }
            for task in group.tasks { task.cancel() }
            for task in group.tasks { await task.value }
        }

        private func nextLaunchToken(name: String, index: Int) -> String {
            launchSequence &+= 1
            return "AEMI_SUPERVISOR_TOKEN=\(getpid())-\(name)-\(index)-\(launchSequence)"
        }

        private func superviseLoop(spec: Spec, index: Int) async {
            var backoff = max(0.1, spec.restartBackoffSeconds)
            let maxBackoff = max(backoff, spec.maxRestartBackoffSeconds)
            while !Task.isCancelled, !stopping {
                let token = nextLaunchToken(name: spec.name, index: index)
                let startTime = ContinuousClock.now
                let since = Self.microsecondsSince1970() - 1_000_000
                let launchedPID = Mutex<Int32?>(nil)
                let exitNote = await runOneReplica(
                    spec: spec,
                    index: index,
                    token: token,
                    launchedPID: launchedPID
                )
                let pid = launchedPID.withLock(\.self) ?? groups[spec.name]?.activePIDs[index]
                clearPID(name: spec.name, index: index)
                let reaped = await Self.sweepOrphans(session: pid, token: token, since: since)
                if !reaped.isEmpty {
                    log("aemi supervisor: reaped \(reaped.count) orphan(s) of \(spec.name)[\(index)]")
                }
                if Task.isCancelled || stopping { break }
                if ContinuousClock.now - startTime > .seconds(10) {
                    backoff = max(0.1, spec.restartBackoffSeconds)
                }
                incrementRestart(name: spec.name, index: index)
                log("aemi supervisor: \(spec.name)[\(index)] \(exitNote); restarting in \(backoff)s")
                try? await Task.sleep(for: .milliseconds(Int(backoff * 1_000)))
                backoff = min(maxBackoff, backoff * 2)
            }
        }

        private nonisolated func runOneReplica(
            spec: Spec,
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
                            await self.recordPID(pid, name: spec.name, index: index)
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
                            await self.recordPID(pid, name: spec.name, index: index)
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

        private func recordPID(_ pid: Int32, name: String, index: Int) {
            groups[name]?.activePIDs[index] = pid
        }

        private func clearPID(name: String, index: Int) {
            groups[name]?.activePIDs.removeValue(forKey: index)
        }

        private func incrementRestart(name: String, index: Int) {
            groups[name]?.restartCounts[index, default: 0] += 1
        }

        private static func buildConfiguration(
            spec: Spec,
            index: Int,
            token: String
        ) -> Configuration {
            var platform = PlatformOptions()
            platform.createSession = true
            let graceMS = Int(max(0.1, spec.shutdownGraceSeconds) * 1_000)
            platform.teardownSequence = [
                .gracefulShutDown(allowedDurationToNextStep: .milliseconds(graceMS))
            ]

            let envMap = buildEnvironment(spec: spec, index: index, token: token)
            var subEnv: [Environment.Key: String] = [:]
            for (k, v) in envMap {
                subEnv[Environment.Key(stringLiteral: k)] = v
            }
            return Configuration(
                executable: .path(FilePath(spec.executable)),
                arguments: Arguments(spec.arguments),
                environment: .custom(subEnv),
                workingDirectory: spec.workingDirectory.map { FilePath($0) },
                platformOptions: platform
            )
        }

        private static func buildEnvironment(
            spec: Spec,
            index: Int,
            token: String
        ) -> [String: String] {
            let parent = currentProcessEnvironment()
            var out: [String: String]
            switch spec.environmentPolicy {
                case .inherit:
                    out = parent
                case .scrubbed:
                    out = parent.filter { EnvironmentPolicy.defaultAllowedKeys.contains($0.key) }
                case .scrubbedAdding(let extra):
                    let allowed = EnvironmentPolicy.defaultAllowedKeys.union(extra)
                    out = parent.filter { allowed.contains($0.key) }
            }
            if out["PATH"] == nil { out["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
            for (k, v) in spec.environment { out[k] = v }
            out["AEMI_PROCESS_NAME"] = spec.name
            out["AEMI_INSTANCE_INDEX"] = "\(index)"
            out["AH_PROCESS_NAME"] = spec.name
            out["AH_INSTANCE_INDEX"] = "\(index)"
            if let eq = token.firstIndex(of: "=") {
                out[String(token[..<eq])] = String(token[token.index(after: eq)...])
            }
            if let portVar = spec.portEnvVar, let base = spec.basePort {
                out[portVar] = "\(Int(base) + index)"
            }
            return out
        }

        private static func currentProcessEnvironment() -> [String: String] {
            guard let pairs = ProcessTable.environment(of: getpid()) else { return [:] }
            var map: [String: String] = [:]
            for entry in pairs {
                guard let eq = entry.firstIndex(of: "=") else { continue }
                map[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
            }
            return map
        }

        /// Sweeps any remaining processes in the ended child's POSIX session or carrying its unique
        /// launch token (ADR 0028 — catches grandchildren that called `setpgrp`).
        ///
        /// Runs inside an uncancellable task so `Task.sleep` between `SIGTERM` and `SIGKILL` is never
        /// aborted when the parent supervise task is cancelled during `stopGroup` / `stopAll`.
        private static func sweepOrphans(
            session: Int32?,
            token: String,
            since: Int64
        ) async -> [Int32] {
            let me = getpid()
            let procs = ProcessTable.list(startedSince: since)
            var targets: [Int32] = []
            for p in procs where p.pid != me {
                let sameSession = session.map { p.session == $0 } ?? false
                let hasToken = !sameSession && ProcessTable.environment(of: p.pid, contains: token)
                if sameSession || hasToken { targets.append(p.pid) }
            }
            guard !targets.isEmpty else { return [] }
            for pid in targets { _ = ProcessTable.send(SIGTERM, to: pid) }
            await Task {
                try? await Task.sleep(for: .milliseconds(250))
            }
            .value
            for pid in targets { _ = ProcessTable.send(SIGKILL, to: pid) }
            return targets
        }

        private static func microsecondsSince1970() -> Int64 {
            var tv = timeval()
            _ = unsafe gettimeofday(&tv, nil)
            return Int64(tv.tv_sec) * 1_000_000 + Int64(tv.tv_usec)
        }
    }
#endif
