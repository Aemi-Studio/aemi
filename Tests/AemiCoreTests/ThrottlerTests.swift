import AemiCore
import Synchronization
import Testing

@testable import AemiTestKit

@Suite("Throttler")
struct ThrottlerTests {
    /// Each call chains a task onto the previous one and keeps only the new tail, so once a caller drops
    /// the job it was given, the tail's task is the only owner of its predecessor. Reading a freed
    /// predecessor traps, which is why this runs in a child process.
    @Test func `calls whose jobs are dropped run to completion`() async {
        await #expect(processExitsWith: .success) {
            let throttler = Throttler<Void, Never>(interval: 0)
            for _ in 0 ..< 1_000 {
                let job = await throttler {}
                _ = await job?.value()
            }
        }
    }

    @Test func `the next operation waits out the interval on the throttler's clock, measured from the last one's end`()
        async throws
    {
        let clock = TestClock()
        let throttler = Throttler<Void, Never>(interval: .seconds(10), clock: clock)
        let ran = Mutex(0)
        _ = await (await throttler { ran.withLock { $0 += 1 } })?.value()
        #expect(ran.withLock(\.self) == 1, "the first runs at once")
        clock.advance(by: .seconds(4))
        let second = await throttler { ran.withLock { $0 += 1 } }
        let slept = await withDeadline(within: .seconds(10)) { try? await clock.waitForSleepers(atLeast: 1) }
        try #require(slept != nil, "the second operation waits for the interval")
        clock.advance(by: .seconds(5))
        #expect(ran.withLock(\.self) == 1, "one second of the interval is left")
        clock.advance(by: .seconds(1))
        let ended = await withDeadline(within: .seconds(10)) { _ = await second?.value() }
        #expect(ended != nil && ran.withLock(\.self) == 2)
    }
}
