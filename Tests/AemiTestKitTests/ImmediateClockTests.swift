import AemiKernel
import AemiTestKit
import Testing

@Suite struct ImmediateClockTests {
    @Test func sleepAdvancesOffsetWithoutWaiting() async throws {
        let clock = ImmediateClock()
        try await clock.sleep(for: .seconds(1_000_000))
        #expect(clock.now.offset >= .seconds(1_000_000))
        // Earlier deadlines never move time backwards.
        try await clock.sleep(until: TestClock.Instant(offset: .seconds(1)))
        #expect(clock.now.offset == .seconds(1_000_000))
    }

    @Test func sleepHonorsPreCancellation() async {
        let clock = ImmediateClock()
        let outcome = await Task { () -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await clock.sleep(for: .seconds(1))
                return "completed"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "other"
            }
        }
        .value

        #expect(outcome == "cancelled")
        #expect(clock.now.offset == .zero)
    }

    @Test func testClockRunDrainsDistinctDeadlines() async throws {
        let clock = TestClock()
        let completions = await withTaskGroup(of: Int.self) { group in
            for i in 1 ... 3 {
                group.addTask {
                    try? await clock.sleep(for: .seconds(Int64(i)))
                    return 1
                }
            }
            try? await clock.waitForSleepers(atLeast: 3)
            let drained = await clock.run()
            #expect(drained)
            var total = 0
            for await count in group { total += count }
            return total
        }
        #expect(completions == 3)
        #expect(clock.now.offset == .seconds(3))
    }

    @Test func testClockRunReportsCapExceeded() async throws {
        let clock = TestClock()
        let sleeper = Task {
            try await clock.sleep(for: .seconds(1))
        }
        try await clock.waitForSleepers(atLeast: 1)
        let exceeded = Locked<Int?>(nil)
        let drained = await clock.run(advancementCap: 0) { cap in
            exceeded.withLock { $0 = cap }
        }
        #expect(!drained)
        #expect(exceeded.withLock { $0 } == 0)
        #expect(clock.sleeperCount == 1)
        sleeper.cancel()
        await #expect(throws: CancellationError.self) {
            try await sleeper.value
        }
        #expect(clock.sleeperCount == 0)
    }
}
