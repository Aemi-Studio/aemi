//
//  SupervisorTests.swift
//  AemiRuntimeTests
//
//  TDD verification for Phase A1 (`AemiRuntime.Supervisor` + `RestartIntensityTracker`).
//

import AemiKernel
import AemiRuntime
import AemiTestKit
import Synchronization
import Testing

@Suite("AemiRuntime — OTP Supervisor & RestartIntensity")
struct SupervisorTests {
    private struct BoomError: Error {}

    @Test("RestartIntensityTracker enforces sliding window and resets as crashes age out")
    func restartIntensitySlidingWindow() {
        var tracker = RestartIntensityTracker(
            intensity: RestartIntensity(maxRestarts: 2, window: .seconds(5))
        )
        let ok1 = tracker.recordCrash(at: 1_000_000_000)
        let ok2 = tracker.recordCrash(at: 2_000_000_000)
        let ok3 = tracker.recordCrash(at: 3_000_000_000)
        let ok4 = tracker.recordCrash(at: 6_500_000_000)
        #expect(ok1)
        #expect(ok2)
        #expect(!ok3)
        #expect(ok4)
        #expect(tracker.recentCount == 2)
    }

    @Test("oneForOne restarts only the failing child and leaves healthy siblings running")
    func oneForOneIsolatesSibling() async throws {
        let spy = TaskProviderSpy(label: "sup-oneForOne")
        let aStarts = Atomic<Int>(0)
        let bStarts = Atomic<Int>(0)
        let (recovered, recoveredCont) = AsyncStream.makeStream(of: Void.self)

        let supervisor = Supervisor(
            strategy: .oneForOne,
            intensity: RestartIntensity(maxRestarts: 3, window: .seconds(10)),
            children: [
                SupervisorChildSpec(id: "healthy") {
                    aStarts.add(1, ordering: .relaxed)
                    try? await Task.sleep(for: .seconds(30))
                },
                SupervisorChildSpec(id: "flaky") {
                    let n = bStarts.add(1, ordering: .relaxed).newValue
                    if n == 1 {
                        throw BoomError()
                    }
                    recoveredCont.yield(())
                    recoveredCont.finish()
                    try? await Task.sleep(for: .seconds(30))
                }
            ],
            taskProvider: spy,
            now: { 1_000_000_000 },
            sleep: { _ in }
        )

        await supervisor.start()
        var iter = recovered.makeAsyncIterator()
        _ = await iter.next()

        let statuses = await supervisor.statuses()
        #expect(aStarts.load(ordering: .relaxed) == 1)
        #expect(bStarts.load(ordering: .relaxed) == 2)
        #expect(statuses.first(where: { $0.id == "healthy" })?.restarts == 0)
        #expect(statuses.first(where: { $0.id == "flaky" })?.restarts == 1)

        await supervisor.stop()
        try await spy.waitForAllTasks()
    }

    @Test("restForOne restarts the failing child and downstream dependents but not upstream")
    func restForOneCascadesDownstreamOnly() async throws {
        let spy = TaskProviderSpy(label: "sup-restForOne")
        let upstream = Atomic<Int>(0)
        let mid = Atomic<Int>(0)
        let downstream = Atomic<Int>(0)
        let (done, doneCont) = AsyncStream.makeStream(of: Void.self)

        let supervisor = Supervisor(
            strategy: .restForOne,
            intensity: RestartIntensity(maxRestarts: 3, window: .seconds(10)),
            children: [
                SupervisorChildSpec(id: "upstream") {
                    upstream.add(1, ordering: .relaxed)
                    try? await Task.sleep(for: .seconds(30))
                },
                SupervisorChildSpec(id: "middle") {
                    let n = mid.add(1, ordering: .relaxed).newValue
                    if n == 1 {
                        try? await Task.sleep(for: .milliseconds(10))
                        throw BoomError()
                    }
                    try? await Task.sleep(for: .seconds(30))
                },
                SupervisorChildSpec(id: "downstream") {
                    let n = downstream.add(1, ordering: .relaxed).newValue
                    if n >= 2 {
                        doneCont.yield(())
                        doneCont.finish()
                    }
                    try? await Task.sleep(for: .seconds(30))
                }
            ],
            taskProvider: spy,
            now: { 1_000_000_000 },
            sleep: { _ in }
        )

        await supervisor.start()
        var iter = done.makeAsyncIterator()
        _ = await iter.next()

        #expect(upstream.load(ordering: .relaxed) == 1)
        #expect(mid.load(ordering: .relaxed) == 2)
        #expect(downstream.load(ordering: .relaxed) == 2)

        await supervisor.stop()
        try await spy.waitForAllTasks()
    }

    @Test("exceeding RestartIntensity stops all siblings, notifies escalation, and emits monitor events")
    func exceedingIntensityEscalatesAndStopsTree() async throws {
        let spy = TaskProviderSpy(label: "sup-escalate")
        let escalatedTrigger = Lock<String?>(nil)
        let clock = Atomic<Int64>(1_000_000_000)

        let supervisor = Supervisor(
            strategy: .oneForOne,
            intensity: RestartIntensity(maxRestarts: 2, window: .seconds(10)),
            children: [
                SupervisorChildSpec(id: "crasher") {
                    throw BoomError()
                },
                SupervisorChildSpec(id: "innocent") {
                    try? await Task.sleep(for: .seconds(30))
                }
            ],
            taskProvider: spy,
            now: { clock.add(100_000_000, ordering: .relaxed).newValue },
            sleep: { _ in },
            onEscalation: { trigger, _ in
                escalatedTrigger.withLock { $0 = trigger }
            }
        )

        let events = await supervisor.monitor()
        await supervisor.start()

        var observed: [SupervisorEvent] = []
        for await event in events {
            observed.append(event)
        }

        #expect(await supervisor.currentState == .escalated(trigger: "crasher"))
        #expect(escalatedTrigger.withLock(\.self) == "crasher")
        #expect(
            observed.contains {
                if case .escalated(trigger: "crasher", _) = $0 { return true }
                return false
            }
        )
        let statuses = await supervisor.statuses()
        #expect(statuses.allSatisfy { !$0.running })
        try await spy.waitForAllTasks()
    }

    @Test("transient child restarts on error and retires cleanly on normal return; temporary never restarts")
    func transientAndTemporaryPolicies() async throws {
        let spy = TaskProviderSpy(label: "sup-policies")
        let transientRuns = Atomic<Int>(0)
        let temporaryRuns = Atomic<Int>(0)

        let supervisor = Supervisor(
            strategy: .oneForOne,
            intensity: RestartIntensity(maxRestarts: 5, window: .seconds(10)),
            children: [
                SupervisorChildSpec(id: "transient-job", restart: .transient) {
                    let n = transientRuns.add(1, ordering: .relaxed).newValue
                    if n == 1 {
                        throw BoomError()
                    }
                },
                SupervisorChildSpec(id: "temp-job", restart: .temporary) {
                    temporaryRuns.add(1, ordering: .relaxed)
                    throw BoomError()
                }
            ],
            taskProvider: spy,
            now: { 1_000_000_000 },
            sleep: { _ in }
        )

        await supervisor.start()
        try await spy.waitForAllTasks()

        #expect(transientRuns.load(ordering: .relaxed) == 2)
        #expect(temporaryRuns.load(ordering: .relaxed) == 1)

        await supervisor.stop()
        try await spy.waitForAllTasks()
    }

    @Test("addChild rejects duplicate child ids")
    func rejectsDuplicateChildID() async {
        let sup = Supervisor(children: [
            SupervisorChildSpec(id: "worker", restart: .temporary) {
                try? await Task.sleep(for: .seconds(5))
            }
        ])
        let added = await sup.addChild(SupervisorChildSpec(id: "worker", restart: .temporary) {})
        #expect(!added)
        let addedUnique = await sup.addChild(SupervisorChildSpec(id: "worker-2", restart: .temporary) {})
        #expect(addedUnique)
        await sup.stop()
    }

    @Test("stop honors per-child shutdownTimeout when a child ignores cancellation")
    func stopHonorsShutdownTimeout() async {
        let gate = Lock<CheckedContinuation<Void, Never>?>(nil)
        let sup = Supervisor(children: [
            SupervisorChildSpec(id: "stubborn", restart: .temporary, shutdownTimeout: .milliseconds(50)) {
                await withCheckedContinuation { cont in
                    gate.withLock { $0 = cont }
                }
            }
        ])
        await sup.start()
        try? await Task.sleep(for: .milliseconds(10))
        let start = ContinuousClock.now
        await sup.stop()
        #expect(ContinuousClock.now - start < .seconds(2))
        gate.withLock {
            $0?.resume()
            $0 = nil
        }
    }

    @Test("shutdownTimeout routes through injected sleep and taskProvider seams")
    func shutdownTimeoutUsesInjectedSeams() async throws {
        let spy = TaskProviderSpy(label: "sup-timeout-seam")
        let sleepRequested = Lock<Duration?>(nil)
        let gate = Lock<CheckedContinuation<Void, Never>?>(nil)
        let sup = Supervisor(
            children: [
                SupervisorChildSpec(id: "stubborn", restart: .temporary, shutdownTimeout: .seconds(42)) {
                    await withCheckedContinuation { cont in
                        gate.withLock { $0 = cont }
                    }
                }
            ],
            taskProvider: spy,
            sleep: { duration in
                sleepRequested.withLock { $0 = duration }
            }
        )
        await sup.start()
        try? await Task.sleep(for: .milliseconds(10))
        await sup.stop()
        #expect(sleepRequested.withLock(\.self) == .seconds(42))
        gate.withLock {
            $0?.resume()
            $0 = nil
        }
        try await spy.waitForAllTasks()
    }
}
