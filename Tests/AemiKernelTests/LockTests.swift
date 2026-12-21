import AemiKernel
import AemiTestKit
import Synchronization
import Testing

private struct CounterError: Error, Equatable {
    let code: Int
}

private struct NonCopyableCounter: ~Copyable {
    var value: Int

    mutating func increment() -> Int {
        value += 1
        return value
    }
}

private struct NonCopyableReceipt: ~Copyable {
    let total: Int
}

@Suite("Lock & Locked")
struct LockTests {
    @Test("Lock matches Synchronization.Mutex memory layout with zero byte overhead")
    func layoutMatchesMutex() {
        #expect(MemoryLayout<Lock<Int>>.size == MemoryLayout<Mutex<Int>>.size)
        #expect(MemoryLayout<Lock<Int>>.stride == MemoryLayout<Mutex<Int>>.stride)
        #expect(MemoryLayout<Lock<Int>>.alignment == MemoryLayout<Mutex<Int>>.alignment)
        #expect(MemoryLayout<Lock<Void>>.size == MemoryLayout<Mutex<Void>>.size)
        #expect(MemoryLayout<Lock<Void>>.stride == MemoryLayout<Mutex<Void>>.stride)
        #expect(MemoryLayout<Lock<Void>>.alignment == MemoryLayout<Mutex<Void>>.alignment)
    }

    @Test("Lock guards mutable state and supports typed throws")
    func lockBasicAndTypedThrows() {
        let lock = Lock(10)
        let doubled = lock.withLock { state -> Int in
            state *= 2
            return state
        }
        #expect(doubled == 20)

        do {
            try lock.withLock { (state) throws(CounterError) in
                state += 5
                throw CounterError(code: 42)
            }
            Issue.record("expected CounterError")
        } catch {
            #expect(error == CounterError(code: 42))
        }

        // State mutation before throw is preserved and lock is released cleanly.
        #expect(lock.withLock { $0 } == 25)
    }

    @Test("Lock supports non-copyable payloads and return values")
    func lockNonCopyablePayloadAndReturn() {
        let lock = Lock(NonCopyableCounter(value: 0))
        let receipt = lock.withLock { counter -> NonCopyableReceipt in
            let next = counter.increment()
            return NonCopyableReceipt(total: next)
        }
        #expect(receipt.total == 1)

        let maybeReceipt = lock.withLockIfAvailable { counter -> NonCopyableReceipt in
            let next = counter.increment()
            return NonCopyableReceipt(total: next)
        }
        switch maybeReceipt {
            case .some(let second):
                #expect(second.total == 2)
            case .none:
                Issue.record("expected lock acquisition")
        }
    }

    @Test("Lock<Void> supports zero-argument init and exclusive sections")
    func lockVoidConvenience() {
        let lock = Lock()
        let first = lock.withLock { _ in 1 }
        let second = lock.withLockIfAvailable { _ in 2 }
        #expect(first == 1)
        #expect(second == 2)
    }

    @Test("withLockIfAvailable returns nil while another thread holds the lock")
    func tryLockContention() {
        let lock = Locked(0)
        let entered = ThreadGate()
        let release = ThreadGate()
        let finished = ThreadGate()

        let started = DetachedThread.start {
            lock.withLock { value in
                value = 1
                entered.open()
                release.waitUntilOpen()
            }
            finished.open()
        }
        #expect(started)

        entered.waitUntilOpen()
        let contended = lock.withLockIfAvailable { $0 }
        #expect(contended == nil)

        release.open()
        finished.waitUntilOpen()

        let uncontended = lock.withLockIfAvailable { $0 }
        #expect(uncontended == 1)
    }

    @Test("Locked boxes non-copyable state in arrays and across threads")
    func lockedCopyableConvenience() {
        let shards: [Locked<NonCopyableCounter>] = (0 ..< 4)
            .map { _ in
                Locked(NonCopyableCounter(value: 0))
            }
        let voidLock = Locked()
        voidLock.withLock { _ in }
        #expect(voidLock.withLockIfAvailable { _ in 7 } == 7)

        let iterations = 250
        let threadCount = 8
        let done = ThreadGate()
        let remaining = Atomic<Int>(threadCount)

        for index in 0 ..< threadCount {
            let shard = shards[index % shards.count]
            let started = DetachedThread.start {
                for _ in 0 ..< iterations {
                    _ = shard.withLock { $0.increment() }
                }
                if remaining.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == 0 {
                    done.open()
                }
            }
            #expect(started)
        }
        done.waitUntilOpen()

        let total = shards.reduce(0) { sum, shard in
            sum + shard.withLock { $0.value }
        }
        #expect(total == threadCount * iterations)
    }

    @Test("Lock and ByteBufferPool survive multi-threaded contention cleanly")
    func multiThreadedContention() {
        final class Counter: Sendable {
            let value = Lock(0)
        }
        let counter = Counter()
        let pool = ByteBufferPool()
        let iterations = 400
        let threadCount = 8
        let done = ThreadGate()
        let remaining = Atomic<Int>(threadCount)

        for _ in 0 ..< threadCount {
            let started = DetachedThread.start {
                for step in 0 ..< iterations {
                    counter.value.withLock { $0 += 1 }
                    var buffer = pool.take()
                    buffer.append(UInt8(truncatingIfNeeded: step))
                    pool.recycle(buffer)
                }
                if remaining.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == 0 {
                    done.open()
                }
            }
            #expect(started)
        }
        done.waitUntilOpen()

        #expect(counter.value.withLock { $0 } == threadCount * iterations)
    }
}
