//
//  ProcessSupervisorOTPTests.swift
//  AemiProcessTests
//
//  TDD verification for Phase A2: ProcessSupervisor TaskProvider injection, OTP RestartIntensity
//  crash-loop escalation, and zero-downtime rolling reconcile.
//

#if os(macOS) || os(Linux)
    import AemiKernel
    import AemiProcess
    import AemiRuntime
    import Synchronization
    import Testing

    /// Lightweight TaskProvider probe for `AemiProcessTests` (avoids pulling `AemiTestKit`'s
    /// `SystemPackage` symbols into `AemiProcessTests` alongside `Subprocess`'s `System`).
    private final class CountingTaskProvider: TaskProvider, Sendable {
        private let state = Lock<(spawned: Int, tasks: [Task<Void, Never>])>((0, []))

        var spawnedCount: Int { state.withLock(\.spawned) }

        @discardableResult
        func task<Success: Sendable>(
            role _: TaskRole,
            priority: TaskPriority?,
            operation: sending @escaping @isolated(any) () async -> Success
        ) -> Task<Success, Never> {
            let created = Task(priority: priority, operation: operation)
            let waiter = Task<Void, Never> { _ = await created.value }
            state.withLock {
                $0.spawned &+= 1
                $0.tasks.append(waiter)
            }
            return created
        }

        @discardableResult
        func task<Success: Sendable>(
            role _: TaskRole,
            priority: TaskPriority?,
            operation: sending @escaping @isolated(any) () async throws -> Success
        ) -> Task<Success, any Error> {
            let created = Task(priority: priority, operation: operation)
            let waiter = Task<Void, Never> { _ = try? await created.value }
            state.withLock {
                $0.spawned &+= 1
                $0.tasks.append(waiter)
            }
            return created
        }

        func waitAll() async {
            while true {
                let batch = state.withLock { s -> [Task<Void, Never>] in
                    let pending = s.tasks
                    s.tasks.removeAll()
                    return pending
                }
                if batch.isEmpty {
                    return
                }
                for task in batch {
                    await task.value
                }
            }
        }
    }

    @Suite("AemiProcess — OTP RestartIntensity, TaskProvider & Rolling Reconcile")
    struct ProcessSupervisorOTPTests {
        @Test("trips OTP RestartIntensity on crash-looping child and routes tasks via TaskProvider")
        func tripsRestartIntensityAndSettlesViaTaskProvider() async throws {
            let spy = CountingTaskProvider()
            let escalatedName = Lock<String?>(nil)
            let supervisor = ProcessSupervisor(
                log: { _ in },
                taskProvider: spy,
                onEscalation: { name, _ in
                    escalatedName.withLock { $0 = name }
                }
            )
            // `/usr/bin/false` exits immediately with code 1 -> 2 restarts allowed, 3rd triggers escalation.
            let spec = ProcessSupervisor.Spec(
                name: "crasher",
                executable: "/usr/bin/false",
                restartBackoffSeconds: 0.05,
                maxRestartBackoffSeconds: 0.1,
                shutdownGraceSeconds: 0.5,
                io: .discard,
                restartIntensity: RestartIntensity(maxRestarts: 2, window: .seconds(10))
            )
            await supervisor.reconcile(to: [spec])
            await spy.waitAll()

            let statuses = await supervisor.statuses()
            #expect(escalatedName.withLock(\.self) == "crasher")
            #expect(statuses.count == 1)
            #expect(statuses[0].escalated == true)
            #expect(statuses[0].running == false)
            #expect(spy.spawnedCount >= 1)

            await supervisor.stopAll()
        }

        @Test("rolling reconcile starts new generation before draining old generation")
        func rollingReconcileOverlap() async throws {
            let spy = CountingTaskProvider()
            let supervisor = ProcessSupervisor(log: { _ in }, taskProvider: spy)

            let v1 = ProcessSupervisor.Spec(
                name: "worker",
                executable: "/bin/sleep",
                arguments: ["20"],
                shutdownGraceSeconds: 0.5,
                io: .discard
            )
            await supervisor.reconcile(to: [v1])
            var pidV1: Int32?
            for _ in 0 ..< 40 {
                pidV1 = await supervisor.statuses().first?.pid
                if pidV1 != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let firstPID = try #require(pidV1)

            // Reconcile to v2 with a readinessCheck that verifies the new PID appears while v1 is
            // still alive (zero-downtime overlap!).
            let v2 = ProcessSupervisor.Spec(
                name: "worker",
                executable: "/bin/sleep",
                arguments: ["30"],
                shutdownGraceSeconds: 0.5,
                io: .discard
            )
            let sawOverlap = Atomic<Bool>(false)
            await supervisor.reconcile(to: [v2]) { _ in
                for _ in 0 ..< 40 {
                    if let newPID = await supervisor.statuses().first?.pid, newPID != firstPID {
                        if ProcessTable.session(of: firstPID) != nil {
                            sawOverlap.store(true, ordering: .releasing)
                        }
                        return true
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                return false
            }

            let secondPID = try #require(await supervisor.statuses().first?.pid)
            #expect(secondPID != firstPID)
            let overlapObserved = sawOverlap.load(ordering: .acquiring)
            #expect(overlapObserved)

            await supervisor.stopAll()
            await spy.waitAll()
        }
    }
#endif
