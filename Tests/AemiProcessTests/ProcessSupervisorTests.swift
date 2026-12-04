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
        @Test(
            "spawns multi-instance session-isolated replicas, exposes live ProcessTable usage, and reconciles cleanly"
        )
        func multiInstanceAndReconcile() async throws {
            let supervisor = ProcessSupervisor { _ in
                // quiet test logger
            }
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
            var statuses: [ProcessSupervisor.InstanceStatus] = []
            for _ in 0 ..< 40 {
                statuses = await supervisor.statuses()
                if statuses.count == 2, statuses.allSatisfy(\.running) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(statuses.count == 2)
            let allRunning = statuses.allSatisfy(\.running)
            #expect(allRunning)
            let pidsBefore = statuses.compactMap(\.pid)
            #expect(pidsBefore.count == 2)

            // Every replica leads its own POSIX session (`session == pid`) and exposes live usage!
            for pid in pidsBefore {
                #expect(ProcessTable.session(of: pid) == pid)
            }
            let allHaveUsage = statuses.allSatisfy { $0.usage != nil }
            #expect(allHaveUsage)

            // Reconciling with the identical spec keeps exact PIDs untouched.
            await supervisor.reconcile(to: [spec])
            let afterSame = await supervisor.statuses()
            #expect(afterSame.compactMap(\.pid) == pidsBefore)

            // Stopping gracefully terminates every child and leaves nothing alive.
            await supervisor.stopAll()
            let afterStop = await supervisor.statuses()
            #expect(afterStop.isEmpty)
            for pid in pidsBefore {
                #expect(ProcessTable.session(of: pid) == nil)
            }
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
    }
#endif
