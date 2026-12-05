#if os(macOS) || os(Linux)
    internal import Subprocess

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

    extension ProcessSupervisor {
        static func buildConfiguration(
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

        static func buildEnvironment(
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

        static func currentProcessEnvironment() -> [String: String] {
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
        static func sweepOrphans(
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

        static func microsecondsSince1970() -> Int64 {
            var tv = timeval()
            _ = unsafe gettimeofday(&tv, nil)
            return Int64(tv.tv_sec) * 1_000_000 + Int64(tv.tv_usec)
        }
    }
#endif
