internal import AemiRuntime
internal import Synchronization
import Testing

@testable import AemiTestKit

/// Driven by a test clock and a task spy: each step waits for the debouncer's own sleeper or task, never for time.
@Suite("Debouncer", .timeLimit(.minutes(1)))
struct DebouncerTests {
    private final class Runs: Sendable {
        let labels = Mutex<[String]>([])
        func add(_ label: String) { labels.withLock { $0.append(label) } }
        var all: [String] { labels.withLock(\.self) }
    }

    @Test func `a burst of calls runs only the last action, delay after it`() async throws {
        let clock = TestClock()
        let spy = TaskProviderSpy()
        let debouncer = Debouncer(delay: .milliseconds(500), clock: clock, taskProvider: spy)
        let runs = Runs()
        for label in ["a", "b", "c"] {
            let mark = clock.registrationMark()
            debouncer { runs.add(label) }
            try await clock.waitForSleepers(1, after: mark)
            clock.advance(by: .milliseconds(200))
        }
        #expect(runs.all.isEmpty, "each call started the wait over")
        clock.advance(by: .milliseconds(300))
        try await spy.waitForAllTasks(timeout: .seconds(10))
        #expect(runs.all == ["c"])
    }

    @Test func `cancel drops the waiting action`() async throws {
        let clock = TestClock()
        let spy = TaskProviderSpy()
        let debouncer = Debouncer(delay: .seconds(1), clock: clock, taskProvider: spy)
        let runs = Runs()
        debouncer { runs.add("dropped") }
        try await clock.waitForSleepers(atLeast: 1)
        debouncer.cancel()
        try await spy.waitForAllTasks(timeout: .seconds(10))
        clock.advance(by: .seconds(2))
        #expect(runs.all.isEmpty)
    }

    @Test func `a call during a running action does not cancel it, and runs after its own delay`() async throws {
        let clock = TestClock()
        let spy = TaskProviderSpy()
        let debouncer = Debouncer(delay: .seconds(1), clock: clock, taskProvider: spy)
        let runs = Runs()
        let inFirst = AsyncLatch()
        let release = AsyncLatch()
        let firstDone = AsyncLatch()
        debouncer {
            inFirst.open()
            try? await release.wait()
            runs.add(Task.isCancelled ? "first cancelled" : "first")
            firstDone.open()
        }
        try await clock.waitForSleepers(atLeast: 1)
        clock.advance(by: .seconds(1))
        try? await inFirst.wait()
        let mark = clock.registrationMark()
        debouncer { runs.add("second") }
        try await clock.waitForSleepers(1, after: mark)
        release.open()
        try? await firstDone.wait()
        clock.advance(by: .seconds(1))
        try await spy.waitForAllTasks(timeout: .seconds(10))
        #expect(runs.all == ["first", "second"])
    }
}
