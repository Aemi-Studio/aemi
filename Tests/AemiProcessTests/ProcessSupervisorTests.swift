#if os(macOS) || os(Linux)
    import AemiProcess
    import Foundation
    import Testing

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #endif

    @Suite("AemiProcess — ProcessSupervisor (swift-subprocess + ProcessTable)")
    struct ProcessSupervisorTests {
        private func waitForRunningStatuses(
            _ supervisor: ProcessSupervisor,
            count expectedCount: Int
        ) async throws -> [ProcessSupervisor.InstanceStatus] {
            var statuses: [ProcessSupervisor.InstanceStatus] = []
            for _ in 0 ..< 40 {
                statuses = await supervisor.statuses()
                if statuses.count == expectedCount, statuses.allSatisfy(\.running) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            return statuses
        }

        private func verifySessionAndStop(
            _ supervisor: ProcessSupervisor,
            spec: ProcessSupervisor.Spec,
            pidsBefore: [Int32]
        ) async {
            for pid in pidsBefore {
                let session: Int32? = ProcessTable.session(of: pid)
                #expect(session == pid)
            }
            await supervisor.reconcile(to: [spec])
            let afterSame: [Int32] = await supervisor.statuses().compactMap(\.pid)
            #expect(afterSame == pidsBefore)

            await supervisor.stopAll()
            let afterStop: [ProcessSupervisor.InstanceStatus] = await supervisor.statuses()
            #expect(afterStop.isEmpty)
            for pid in pidsBefore {
                let session: Int32? = ProcessTable.session(of: pid)
                #expect(session == nil)
            }
        }

        @Test(
            "spawns multi-instance session-isolated replicas, exposes live ProcessTable usage, and reconciles cleanly"
        )
        func multiInstanceAndReconcile() async throws {
            let supervisor = ProcessSupervisor { _ in }
            let spec = ProcessSupervisor.Spec(
                name: "sleepers",
                executable: "/bin/sleep",
                arguments: ["30"],
                instances: 2,
                portEnvVar: "PORT",
                basePort: 42_000,
                shutdownGraceSeconds: 1,
                io: .discard
            )
            await supervisor.reconcile(to: [spec])
            let statuses = try await waitForRunningStatuses(supervisor, count: 2)
            let count = statuses.count
            let allRunning = statuses.allSatisfy(\.running)
            let pidsBefore: [Int32] = statuses.compactMap(\.pid)
            let allHaveUsage = statuses.allSatisfy { $0.usage != nil }
            #expect(count == 2)
            #expect(allRunning)
            #expect(pidsBefore.count == 2)
            #expect(allHaveUsage)

            await verifySessionAndStop(supervisor, spec: spec, pidsBefore: pidsBefore)
        }

        @Test(
            "sweeps grandchildren that left their process group via ProcessTable session reaping",
            .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/perl"))
        )
        func reapsEscapedGrandchild() async throws {
            let markerFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("aemi-sup-gc-\(UUID().uuidString).pid")
            defer { try? FileManager.default.removeItem(at: markerFile) }

            let script = """
                use POSIX;
                my $c = fork();
                if ($c == 0) {
                    setpgrp(0, 0) or die;
                    open(my $fh, '>', '\(markerFile.path)') or die;
                    print $fh "$$\\n";
                    close($fh);
                    sleep 30;
                    exit 0;
                }
                sleep 30;
                """
            let supervisor = ProcessSupervisor { _ in
                // quiet test logger
            }
            let spec = ProcessSupervisor.Spec(
                name: "orphan-maker",
                executable: "/usr/bin/perl",
                arguments: ["-e", script],
                shutdownGraceSeconds: 0.5,
                io: .discard
            )
            await supervisor.reconcile(to: [spec])
            var grandchildPID: Int32?
            for _ in 0 ..< 80 {
                if let raw = try? String(contentsOf: markerFile, encoding: .utf8),
                    let parsed = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                {
                    grandchildPID = parsed
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            let gcPID = try #require(grandchildPID)
            #expect(ProcessTable.session(of: gcPID) != nil)

            await supervisor.stopAll()
            // The grandchild left its process group via setpgrp(0,0), yet ProcessTable session
            // sweeping terminated it cleanly! Wait briefly for init/kernel to reap the exited entry.
            var gone = false
            for _ in 0 ..< 20 {
                if ProcessTable.session(of: gcPID) == nil {
                    gone = true
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(gone)
        }

        @Test("rolling reconcile rolls back to previous generation when readinessCheck returns false")
        func rollingReconcileRollsBackOnFailedReadiness() async throws {
            let supervisor = ProcessSupervisor { _ in }
            let specV1 = ProcessSupervisor.Spec(
                name: "rolling-app",
                executable: "/bin/sleep",
                arguments: ["30"],
                instances: 1,
                shutdownGraceSeconds: 0.5,
                io: .discard
            )
            await supervisor.reconcile(to: [specV1])
            let before = try await waitForRunningStatuses(supervisor, count: 1)
            let pidV1 = try #require(before.first?.pid)

            let specV2 = ProcessSupervisor.Spec(
                name: "rolling-app",
                executable: "/bin/sleep",
                arguments: ["29"],
                instances: 1,
                shutdownGraceSeconds: 0.5,
                io: .discard
            )
            await supervisor.reconcile(to: [specV2], readinessCheck: { _ in false })
            let after = await supervisor.statuses()
            #expect(after.count == 1)
            #expect(after.first?.pid == pidV1)
            #expect(after.first?.running == true)

            await supervisor.stopAll()
        }
    }
#endif
