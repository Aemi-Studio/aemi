import AemiTestKit
import Testing

/// Real-time waits are hang guards: under a sanitizer, which slows a run many times, their deadlines grow with it, so a wait that
/// passes in a plain run passes there too (Sunset's nightly sanitizer runs, where WebKit and interface waits timed out at their
/// plain deadlines, a different few each night).
struct SanitizerScaleTests {
    @Test func `each sanitizer has its factor, and a plain run none`() {
        #expect(SanitizerScale.factor(for: nil) == 1)
        #expect(SanitizerScale.factor(for: .address) == 5)
        #expect(SanitizerScale.factor(for: .thread) == 10)
    }

    @Test func `this process's factor is its sanitizer's, and durations scale by it`() {
        #expect(SanitizerScale.factor == SanitizerScale.factor(for: SanitizerScale.running))
        #expect(SanitizerScale.scaled(.milliseconds(250)) == .milliseconds(250) * SanitizerScale.factor)
    }

    @Test func `a real-time wait that holds at once does not wait`() async throws {
        try await waitUntil(timeout: .milliseconds(1)) { true }
        #expect(await withDeadline(within: .milliseconds(1)) { 7 } == 7)
    }
}
