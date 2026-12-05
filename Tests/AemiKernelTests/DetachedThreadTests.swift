import AemiKernel
import Synchronization
import Testing

@Suite
struct DetachedThreadTests {
    @Test func `DetachedThread executes work with default and explicit stack sizes`() async {
        let seen = Mutex(0)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let started = DetachedThread.start(stackBytes: 64 << 10) {
                seen.withLock { $0 += 1 }
                continuation.resume()
            }
            #expect(started)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let started = DetachedThread.start {
                seen.withLock { $0 += 10 }
                continuation.resume()
            }
            #expect(started)
        }
        #expect(seen.withLock { $0 } == 11)
    }
}
