//
//  BoundedS3FIFO.swift
//  AemiRuntime
//
//  S3-FIFO cache eviction (Yang, Zhang, Qiu, Yue & Rashmi, SOSP 2023: "FIFO Queues Are All You Need
//  for Cache Eviction"). Replaces classic LRU linked-list pointer chasing on hits with three simple
//  FIFO queues (Small 10%, Main 90%, Ghost key-hash ring) and a 2-bit saturated frequency counter
//  (0...3) per resident entry.
//
//  Properties:
//  - Scan-resistant: one-hit wonders inserted into Small are evicted straight to Ghost without
//    polluting Main, cutting miss ratios 20%–60% on scan-heavy traces (filesystem extents, crawls).
//  - Zero ARC cycles (CWE-401): contiguous slot slab with `Int32` indices, matching `BoundedLRU`.
//  - Strict entry-count bound (CWE-400): capacity is never exceeded.
//

internal import Synchronization

/// A scan-resistant capacity-bounded cache using the S3-FIFO algorithm (Yang et al., SOSP 2023).
///
/// Entries first enter a small 10% probation queue (`Small`) unless their key hash was recently
/// evicted into the `Ghost` ring (in which case they enter `Main` directly). Hits merely increment
/// a 2-bit counter (`min(freq + 1, 3)`) without moving nodes.
public struct BoundedS3FIFO<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private enum QueueKind: UInt8 {
        case free = 0
        case small = 1
        case main = 2
    }

    private struct Slot {
        var key: Key?
        var value: Value?
        var freq: UInt8 = 0
        var queue: QueueKind = .free
    }

    /// Fixed-size FIFO ring of `Int32` slot indices.
    private struct IndexRing {
        private var buf: ContiguousArray<Int32>
        private var head = 0
        private var tail = 0
        private(set) var count = 0

        init(capacity: Int) {
            let cap = Swift.max(capacity, 2)
            self.buf = ContiguousArray(repeating: -1, count: cap)
        }

        mutating func pushBack(_ slot: Int32) {
            if count == buf.count { grow() }
            buf[tail] = slot
            tail += 1
            if tail == buf.count { tail = 0 }
            count += 1
        }

        mutating func popFront() -> Int32? {
            guard count > 0 else { return nil }
            let val = buf[head]
            head += 1
            if head == buf.count { head = 0 }
            count -= 1
            return val
        }

        mutating func removeAll() {
            head = 0
            tail = 0
            count = 0
        }

        private mutating func grow() {
            let newCap = buf.count * 2
            var next = ContiguousArray<Int32>(repeating: -1, count: newCap)
            for i in 0 ..< count {
                next[i] = buf[(head + i) % buf.count]
            }
            buf = next
            head = 0
            tail = count
        }
    }

    /// Maximum number of resident entries.
    public let capacity: Int
    /// Target size of the small probation queue (~10% of capacity, at least 1).
    private let smallCapacity: Int
    /// Target size of the main protected queue.
    private let mainCapacity: Int
    /// Maximum size of the ghost key-hash ring (~90% of capacity).
    private let ghostCapacity: Int

    private var slots: ContiguousArray<Slot> = []
    private var freeSlots: [Int32] = []
    private var indexByKey: [Key: Int32] = [:]
    private var smallQueue: IndexRing
    private var mainQueue: IndexRing
    private var ghostRing: ContiguousArray<Int>
    private var ghostSet: Set<Int> = []
    private var ghostHead = 0
    private var ghostCount = 0

    /// Number of resident entries.
    public var count: Int { indexByKey.count }
    /// Whether the cache holds no entries.
    public var isEmpty: Bool { indexByKey.isEmpty }

    public init(capacity: Int) {
        let cap = Swift.max(1, capacity)
        self.capacity = cap
        let small = Swift.max(1, cap / 10)
        self.smallCapacity = small
        self.mainCapacity = Swift.max(1, cap - small)
        self.ghostCapacity = Swift.max(1, cap - small)
        self.smallQueue = IndexRing(capacity: Swift.max(4, small + 2))
        self.mainQueue = IndexRing(capacity: Swift.max(4, cap - small + 2))
        self.ghostRing = ContiguousArray(repeating: 0, count: Swift.max(1, cap - small))
    }

    /// Looks up `key`, recording a hit (saturated 2-bit frequency bump) when present.
    public mutating func get(_ key: Key) -> Value? {
        guard let idx = indexByKey[key] else { return nil }
        let i = Int(idx)
        if slots[i].freq < 3 { slots[i].freq &+= 1 }
        return slots[i].value
    }

    /// Non-perturbing peek for inspection/metrics.
    public func peek(_ key: Key) -> Value? {
        guard let idx = indexByKey[key] else { return nil }
        return slots[Int(idx)].value
    }

    /// Inserts or updates `(key, value)`, evicting via S3-FIFO when at capacity.
    public mutating func set(_ value: Value, forKey key: Key) {
        if let existing = indexByKey[key] {
            let i = Int(existing)
            slots[i].value = value
            if slots[i].freq < 3 { slots[i].freq &+= 1 }
            return
        }

        while indexByKey.count >= capacity {
            evictOne()
        }

        let slotIdx = allocateSlot(key: key, value: value)
        let keyHash = key.hashValue
        if ghostSet.remove(keyHash) != nil {
            slots[Int(slotIdx)].queue = .main
            mainQueue.pushBack(slotIdx)
        } else {
            slots[Int(slotIdx)].queue = .small
            smallQueue.pushBack(slotIdx)
        }
        indexByKey[key] = slotIdx
    }

    /// Removes `key` if resident, returning its value.
    @discardableResult
    public mutating func remove(_ key: Key) -> Value? {
        guard let idx = indexByKey.removeValue(forKey: key) else { return nil }
        let i = Int(idx)
        let val = slots[i].value
        slots[i].key = nil
        slots[i].value = nil
        slots[i].freq = 0
        slots[i].queue = .free
        freeSlots.append(idx)
        return val
    }

    /// Empties all resident entries and ghost history.
    public mutating func removeAll() {
        indexByKey.removeAll(keepingCapacity: false)
        slots.removeAll(keepingCapacity: false)
        freeSlots.removeAll(keepingCapacity: false)
        smallQueue.removeAll()
        mainQueue.removeAll()
        ghostSet.removeAll(keepingCapacity: false)
        ghostHead = 0
        ghostCount = 0
    }

    private mutating func allocateSlot(key: Key, value: Value) -> Int32 {
        if let recycled = freeSlots.popLast() {
            slots[Int(recycled)] = Slot(key: key, value: value, freq: 0, queue: .free)
            return recycled
        }
        let idx = Int32(slots.count)
        slots.append(Slot(key: key, value: value, freq: 0, queue: .free))
        return idx
    }

    private mutating func evictOne() {
        if smallQueue.count >= smallCapacity, evictFromSmall() {
            return
        }
        if evictFromMain() {
            return
        }
        _ = evictFromSmall()
    }

    private mutating func evictFromSmall() -> Bool {
        while let idx = smallQueue.popFront() {
            let i = Int(idx)
            guard slots[i].queue == .small, let k = slots[i].key else { continue }
            guard slots[i].freq > 0 else {
                // One-hit wonder: evict and record its key hash in Ghost.
                recordGhost(k.hashValue)
                releaseSlot(idx, key: k)
                return true
            }
            // Re-insert hot probation entry into Main (resetting counter to 0).
            slots[i].freq = 0
            slots[i].queue = .main
            mainQueue.pushBack(idx)
            if mainQueue.count > mainCapacity {
                _ = evictFromMain()
            }
        }
        return false
    }

    private mutating func evictFromMain() -> Bool {
        while let idx = mainQueue.popFront() {
            let i = Int(idx)
            guard slots[i].queue == .main, let k = slots[i].key else { continue }
            guard slots[i].freq > 0 else {
                releaseSlot(idx, key: k)
                return true
            }
            slots[i].freq &-= 1
            mainQueue.pushBack(idx)
        }
        return false
    }

    private mutating func releaseSlot(_ idx: Int32, key: Key) {
        let i = Int(idx)
        indexByKey.removeValue(forKey: key)
        slots[i].key = nil
        slots[i].value = nil
        slots[i].freq = 0
        slots[i].queue = .free
        freeSlots.append(idx)
    }

    private mutating func recordGhost(_ keyHash: Int) {
        guard ghostCapacity > 0 else { return }
        if ghostSet.contains(keyHash) { return }
        if ghostCount == ghostCapacity {
            let oldest = ghostRing[ghostHead]
            ghostSet.remove(oldest)
            ghostRing[ghostHead] = keyHash
            ghostHead += 1
            if ghostHead == ghostCapacity { ghostHead = 0 }
        } else {
            let tail = (ghostHead + ghostCount) % ghostCapacity
            ghostRing[tail] = keyHash
            ghostCount += 1
        }
        ghostSet.insert(keyHash)
    }
}

/// Thread-safe sharded S3-FIFO cache (combines SOSP 2023 S3-FIFO scan resistance with 128-byte
/// padded `ShardedMutex` concurrency across Apple Silicon cores).
public final class SharedS3FIFO<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private let shards: ShardedMutex<BoundedS3FIFO<Key, Value>>

    public init(capacity: Int, shards shardCount: Int = 16) {
        let count = Swift.max(1, shardCount)
        let perShard = Swift.max(1, (capacity + count - 1) / count)
        self.shards = ShardedMutex(shards: count) { _ in BoundedS3FIFO(capacity: perShard) }
    }

    public func get(_ key: Key) -> Value? {
        shards.withLock(forKey: key) { $0.get(key) }
    }

    public func set(_ value: Value, forKey key: Key) {
        shards.withLock(forKey: key) { $0.set(value, forKey: key) }
    }

    @discardableResult
    public func remove(_ key: Key) -> Value? {
        shards.withLock(forKey: key) { $0.remove(key) }
    }

    public var count: Int {
        shards.withEveryLock { $0.count }.reduce(0, +)
    }
}
