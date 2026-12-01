internal import AemiKernels

/// SwissTable-style 16-way SIMD open-addressed hash table of `Int32` values whose keys stay where the caller
/// keeps them (ADR 0031): offsets into a parser's source or arena, nodes of a tape.
///
/// Uses a contiguous control-byte array (`0x80` = empty, `0x00...0x7F` = top 7 bits `h2` of the 64-bit hash)
/// probed 16 slots at a time via `AemiKernels.swissMatch16` (NEON `vceqq_u8` / SSE2 `_mm_cmpeq_epi8`),
/// allowing an **87.5% load factor** (7/8) with ~1 cache-line probe per lookup while preserving the exact
/// `HashIndex` API.
///
/// The hash is the caller's: ``KeyedHash`` for keys from untrusted input, so that no input can make probes quadratic.
public struct HashIndex: Sendable {
    @usableFromInline
    struct Slot: Sendable {
        @usableFromInline var hash: UInt64
        /// The value plus one; 0 marks an empty slot.
        @usableFromInline var value: Int32

        @inlinable init(hash: UInt64, value: Int32) {
            self.hash = hash
            self.value = value
        }
    }

    /// Control byte sentinel for an unoccupied slot (high bit set; occupied tags live in `0x00...0x7F`).
    @usableFromInline static let emptyTag: UInt8 = 0x80

    /// `capacity + 16` control bytes (the trailing 16 mirror `ctrl[0 ..< 16]` so every unaligned 16-byte group
    /// load at any `position < capacity` stays strictly in bounds with zero wrap-around branches!).
    @usableFromInline var ctrl: [UInt8]
    @usableFromInline var slots: [Slot]
    @usableFromInline var stored = 0

    /// Room for `capacity` values before the first growth (87.5% load factor, power-of-2 size >= 16).
    public init(capacity: Int = 0) {
        var size = 16
        while (size * 7) / 8 < capacity { size <<= 1 }
        ctrl = Array(repeating: Self.emptyTag, count: size + 16)
        slots = Array(repeating: Slot(hash: 0, value: 0), count: size)
    }

    /// How many values it holds.
    public var count: Int { stored }

    /// 7-bit fingerprint tag (`0x00...0x7F`) extracted from the top bits of `hash`.
    @inlinable @inline(__always)
    static func h2(_ hash: UInt64) -> UInt8 {
        UInt8(truncatingIfNeeded: hash >> 57) & 0x7F
    }

    @usableFromInline
    func matchGroup(_ groupStart: Int, tag: UInt8) -> UInt16 {
        ctrl.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            return unsafe AemiKernels.swissMatch16(base + groupStart, tag: tag)
        }
    }

    /// The first value under `hash` that `matches` accepts, or nil.
    @inlinable
    public func find(hash: UInt64, where matches: (Int32) -> Bool) -> Int32? {
        let mask = slots.count - 1
        let tag = Self.h2(hash)
        var groupStart = Int(truncatingIfNeeded: hash) & mask
        var step = 0
        while true {
            var hits = matchGroup(groupStart, tag: tag)
            while hits != 0 {
                let lane = hits.trailingZeroBitCount
                let pos = (groupStart + lane) & mask
                let slot = slots[pos]
                if slot.hash == hash, matches(slot.value - 1) { return slot.value - 1 }
                hits &= hits &- 1
            }
            if matchGroup(groupStart, tag: Self.emptyTag) != 0 {
                return nil
            }
            step += 16
            groupStart = (groupStart + step) & mask
        }
    }

    /// Adds `value` under `hash`. - Precondition: `value` is non-negative and below `Int32.max`.
    @inlinable
    public mutating func insert(_ value: Int32, hash: UInt64) {
        precondition(value >= 0 && value < .max, "a HashIndex holds values from 0 to Int32.max - 1")
        if (stored + 1) * 8 > slots.count * 7 { grow() }
        place(Slot(hash: hash, value: value + 1))
        stored += 1
    }

    /// The value under `hash` that `matches` accepts; or, when there is none, inserts `value` and returns nil.
    @inlinable
    public mutating func findOrInsert(_ value: Int32, hash: UInt64, where matches: (Int32) -> Bool) -> Int32? {
        if let found = find(hash: hash, where: matches) { return found }
        insert(value, hash: hash)
        return nil
    }

    @inlinable
    mutating func place(_ slot: Slot) {
        let capacity = slots.count
        let mask = capacity - 1
        let tag = Self.h2(slot.hash)
        var groupStart = Int(truncatingIfNeeded: slot.hash) & mask
        var step = 0
        while true {
            let empties = matchGroup(groupStart, tag: Self.emptyTag)
            if empties != 0 {
                let pos = (groupStart + empties.trailingZeroBitCount) & mask
                slots[pos] = slot
                ctrl[pos] = tag
                if pos < 16 { ctrl[capacity + pos] = tag }
                return
            }
            step += 16
            groupStart = (groupStart + step) & mask
        }
    }

    @usableFromInline
    mutating func grow() {
        let old = slots
        let newSize = old.count * 2
        ctrl = Array(repeating: Self.emptyTag, count: newSize + 16)
        slots = Array(repeating: Slot(hash: 0, value: 0), count: newSize)
        for slot in old where slot.value != 0 { place(slot) }
    }
}
