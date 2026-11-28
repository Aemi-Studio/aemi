internal import AemiRuntime
internal import Synchronization
import Testing

@testable import AemiTestKit

/// Every lapse here is a test clock advanced past a sleeper the code registered: no test waits for real time.
@Suite("withTimeLimit", .timeLimit(.minutes(1)))
struct TimeLimitTests {
    @Test func `an operation that ends in time returns its value`() async throws {
        let clock = TestClock()
        let value = try await withTimeLimit(.seconds(5), clock: clock) { 42 }
        #expect(value == 42)
    }

    @Test func `an operation still running when the limit passes is cancelled, and the limit is what is thrown`() async
    {
        let clock = TestClock()
        let cancelled = Mutex(false)
        let waiting = Task {
            try await withTimeLimit(.seconds(5), clock: clock) {
                do {
                    try await Task.sleep(for: .seconds(3_600))
                } catch {
                    cancelled.withLock { $0 = true }
                    throw error
                }
            }
        }
        try? await clock.waitForSleepers(atLeast: 1)
        clock.advance(by: .seconds(4))
        #expect(clock.sleeperCount == 1, "the limit has not passed yet")
        clock.advance(by: .seconds(1))
        let outcome = await withDeadline(within: .seconds(10)) {
            await withTaskCancellationHandler {
                await waiting.result
            } onCancel: {
                waiting.cancel()
            }
        }
        #expect(throws: TimeLimitExceeded.self) { try outcome?.get() }
        #expect(cancelled.withLock { $0 }, "the operation was cancelled, and waited for")
    }

    @Test func `what the operation throws comes back as it is`() async {
        struct Refused: Error {}
        let clock = TestClock()
        await #expect(throws: Refused.self) {
            try await withTimeLimit(.seconds(5), clock: clock) { throw Refused() }
        }
    }

    @Test func `a cancelled caller gets the operation's own end, not a lapsed limit`() async {
        let clock = TestClock()
        let started = AsyncLatch()
        let waiting = Task {
            try await withTimeLimit(.seconds(5), clock: clock) {
                started.open()
                try await Task.sleep(for: .seconds(3_600))
            }
        }
        try? await started.wait()
        waiting.cancel()
        let outcome = await withDeadline(within: .seconds(10)) {
            await withTaskCancellationHandler {
                await waiting.result
            } onCancel: {
                waiting.cancel()
            }
        }
        #expect(throws: CancellationError.self) { try outcome?.get() }
        #expect(clock.now.offset == .zero, "the clock never moved")
    }
}
