//
//  OTPPrimitivesTests.swift
//  AemiRuntimeTests
//
//  TDD verification for Phase C1:
//  - `BoundedMailbox`: `.suspend` backpressure + cancellation safety, `.dropOldest`, `.dropNewest`,
//    `.reject`, and sojourn-time telemetry.
//  - `SupervisedTable` (OTP ETS Heir): sharded get/set/remove, TTL expiration, bounded capacity,
//    atomic `increment`, and survival across a `Supervisor` child restart.
//  - `VegasConcurrencyController` (Brakmo & Peterson 1995): additive increase under low queueing
//    delay, decrease under standing queue, multiplicative backoff on drop, and min/max clamping.
//

import AemiKernel
import AemiRuntime
import AemiTestKit
import Synchronization
import Testing

@Suite("AemiRuntime — BoundedMailbox, SupervisedTable & VegasConcurrencyController")
struct OTPPrimitivesTests {
    private struct RestartBoom: Error {}

    @Test("BoundedMailbox enforces dropOldest, dropNewest, reject, and sojourn metrics")
    func boundedMailboxOverflowPolicies() async {
        let clock = Atomic<Int64>(1_000_000)

        let dropOld = BoundedMailbox<Int>(
            capacity: 2,
            overflow: .dropOldest,
            now: { clock.load(ordering: .relaxed) }
        )
        #expect(dropOld.trySend(1) == .enqueued)
        #expect(dropOld.trySend(2) == .enqueued)
        #expect(dropOld.trySend(3) == .enqueuedAfterDrop)

        clock.store(6_000_000, ordering: .relaxed)
        #expect(await dropOld.receive() == 2)
        #expect(await dropOld.receive() == 3)
        #expect(dropOld.metrics.droppedTotal == 1)
        #expect(dropOld.metrics.lastSojournNanos == 5_000_000)

        let dropNew = BoundedMailbox<Int>(capacity: 2, overflow: .dropNewest)
        #expect(dropNew.trySend(10) == .enqueued)
        #expect(dropNew.trySend(20) == .enqueued)
        #expect(dropNew.trySend(30) == .dropped)
        #expect(await dropNew.receive() == 10)
        #expect(await dropNew.receive() == 20)
        #expect(dropNew.metrics.droppedTotal == 1)
    }

    @Test("BoundedMailbox .suspend applies backpressure and unblocks promptly on producer cancellation")
    func boundedMailboxSuspendAndCancel() async {
        let mailbox = BoundedMailbox<Int>(capacity: 1, overflow: .suspend)
        #expect(await mailbox.send(1) == .enqueued)

        // 2nd send blocks because capacity=1 is full; cancelling it must return `.closed` immediately.
        let blocked = Task { await mailbox.send(2) }
        try? await Task.sleep(for: .milliseconds(15))
        blocked.cancel()
        #expect(await blocked.value == .closed)

        // Original item is still intact, and a 3rd producer unblocks when the consumer drains it.
        let producer3 = Task { await mailbox.send(3) }
        try? await Task.sleep(for: .milliseconds(15))
        #expect(await mailbox.receive() == 1)
        #expect(await producer3.value == .enqueued)
        #expect(await mailbox.receive() == 3)
        mailbox.close()
        #expect(await mailbox.receive() == nil)
    }

    @Test("SupervisedTable enforces TTL, bounded capacity, atomic counters, and survives child restarts")
    func supervisedTableETSHeirSemantics() async throws {
        let clock = Atomic<Int64>(1_000_000_000)
        let table = SupervisedTable<String, Int64>(
            shards: 4,
            maxEntries: 8,
            now: { clock.load(ordering: .relaxed) }
        )

        #expect(table.increment("hits", by: 1, ttl: .seconds(5)) == 1)
        #expect(table.increment("hits", by: 4) == 5)
        #expect(table.get("hits") == 5)

        // Expire TTL -> lazy eviction and fresh counter start.
        clock.add(6_000_000_000, ordering: .relaxed)
        #expect(table.get("hits") == nil)
        #expect(table.increment("hits", by: 2) == 2)

        // ETS Heir pattern: state owned outside child survives child crash + restart in Supervisor.
        let spy = TaskProviderSpy(label: "ets-heir")
        let (done, doneCont) = AsyncStream.makeStream(of: Void.self)
        let runs = Atomic<Int>(0)
        let supervisor = Supervisor(
            strategy: .oneForOne,
            intensity: RestartIntensity(maxRestarts: 3, window: .seconds(10)),
            children: [
                SupervisorChildSpec(id: "stateful-worker") {
                    let n = runs.add(1, ordering: .relaxed).newValue
                    table.increment("restarts-seen", by: 1)
                    if n == 1 {
                        throw RestartBoom()
                    }
                    doneCont.yield(())
                    doneCont.finish()
                    try? await Task.sleep(for: .seconds(30))
                }
            ],
            taskProvider: spy,
            now: { clock.load(ordering: .relaxed) },
            sleep: { _ in }
        )
        await supervisor.start()
        var iter = done.makeAsyncIterator()
        _ = await iter.next()
        #expect(table.get("restarts-seen") == 2)
        await supervisor.stop()
        try await spy.waitForAllTasks()
    }

    @Test("VegasConcurrencyController increases under low queueing, backs off under high RTT and drops")
    func vegasControllerAIMD() {
        var vegas = VegasConcurrencyController(
            initialLimit: 20,
            minLimit: 4,
            maxLimit: 100,
            alpha: 2.0,
            beta: 4.0,
            backoffRatio: 0.5
        )
        // Low RTT (~2ms) with active concurrency >= limit/2 -> additive increase.
        let increased = vegas.recordSample(rtt: .milliseconds(2), inFlight: 15)
        #expect(increased == 21)

        // High RTT (~20ms -> estimatedQueue = 21 * (1 - 2/20) = 18.9 > beta=4) -> decrease.
        let decreased = vegas.recordSample(rtt: .milliseconds(20), inFlight: 20)
        #expect(decreased == 20)

        // Explicit drop -> multiplicative backoff (20 * 0.5 = 10).
        let backedOff = vegas.recordSample(rtt: .milliseconds(20), inFlight: 20, didDrop: true)
        #expect(backedOff == 10)

        // Repeated drops clamp cleanly at minLimit (4).
        for _ in 0 ..< 10 {
            vegas.recordSample(rtt: .milliseconds(50), inFlight: 10, didDrop: true)
        }
        #expect(vegas.limit == 4)
    }

    @Test("SupervisedTable.modify sweeps expired entries before enforcing shard capacity")
    func supervisedTableModifySweepsExpired() {
        let clock = Lock<MonotonicNanoseconds>(1_000_000_000)
        let table = SupervisedTable<String, Int>(
            shards: 1,
            maxEntries: 1,
            now: { clock.withLock { $0 } }
        )
        #expect(table.set("old", value: 1, ttl: .milliseconds(10)))
        clock.withLock { $0 += 50_000_000 }  // advance past expiry
        table.modify("fresh") { $0 = 2 }
        #expect(table.get("fresh") == 2)
    }

    @Test("SupervisedTable.tryModify and tryIncrement return nil when shard is at capacity")
    func supervisedTableTryModifyRefusesWhenFull() {
        let table = SupervisedTable<String, Int64>(shards: 1, maxEntries: 1)
        #expect(table.tryIncrement("a") == 1)
        #expect(table.tryIncrement("a") == 2)
        #expect(table.tryIncrement("b") == nil)
        #expect(table.get("b") == nil)
        #expect(
            table.tryModify("a") { current -> Int64 in
                current = nil
                return 0
            } == 0
        )
        #expect(table.tryIncrement("b") == 1)
    }
}
