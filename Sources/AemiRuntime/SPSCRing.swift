//
//  SPSCRing.swift
//  AemiRuntime
//
//  Wait-free bounded Single-Producer Single-Consumer ring buffer (Lamport, CACM 1977) using Swift 6
//  `Synchronization.Atomic` with acquire/release ordering and 128-byte Apple Silicon cache-line
//  padding between producer `tail` and consumer `head` indices to eliminate false sharing.
//

internal import Synchronization

/// Wait-free bounded Single-Producer Single-Consumer ring buffer.
///
/// Safe for **one** producer thread calling ``push(_:)`` concurrently with **one** consumer thread
/// calling ``pop()`` — zero locks, zero kernel waits, zero steady-state allocations.
public final class SPSCRing<Element: Sendable>: @unchecked Sendable {
    private let mask: Int
    /// Effective usable capacity (power of two minus one, or exact power of two via monotonic indices).
    public let capacity: Int
    private let buffer: UnsafeMutablePointer<Element?>

    // 128-byte Apple Silicon L2 cache-line separation between producer and consumer cursors.
    private let pad0 = CacheLinePad64()
    private let tail = Atomic<Int>(0)  // written only by producer
    private let pad1 = CacheLinePad64()
    private let pad2 = CacheLinePad64()
    private let head = Atomic<Int>(0)  // written only by consumer
    private let pad3 = CacheLinePad64()

    /// Creates a ring buffer whose capacity is `minimumCapacity` rounded up to a power of two (at least 2).
    public init(minimumCapacity: Int) {
        let req = Swift.max(2, minimumCapacity)
        let cap = 1 << (Int.bitWidth - (req - 1).leadingZeroBitCount)
        self.capacity = cap
        self.mask = cap - 1
        let ptr = UnsafeMutablePointer<Element?>.allocate(capacity: cap)
        ptr.initialize(repeating: nil, count: cap)
        self.buffer = ptr
    }

    deinit {
        _ = (pad0.w0, pad1.w0, pad2.w0, pad3.w0)
        buffer.deinitialize(count: capacity)
        buffer.deallocate()
    }

    /// Attempts to enqueue `element` (producer thread only). Returns `false` if the ring is full.
    @discardableResult
    public func push(_ element: Element) -> Bool {
        let t = tail.load(ordering: .relaxed)
        let h = head.load(ordering: .acquiring)
        guard t &- h < capacity else { return false }
        buffer[t & mask] = element
        tail.store(t &+ 1, ordering: .releasing)
        return true
    }

    /// Attempts to dequeue the oldest element (consumer thread only). Returns `nil` if empty.
    public func pop() -> Element? {
        let h = head.load(ordering: .relaxed)
        let t = tail.load(ordering: .acquiring)
        guard h != t else { return nil }
        let slot = h & mask
        let item = buffer[slot]
        buffer[slot] = nil
        head.store(h &+ 1, ordering: .releasing)
        return item
    }

    /// Approximate number of elements currently queued.
    public var count: Int {
        let t = tail.load(ordering: .acquiring)
        let h = head.load(ordering: .acquiring)
        return Swift.max(0, t &- h)
    }

    /// Whether the ring currently appears empty.
    public var isEmpty: Bool { count == 0 }
}
