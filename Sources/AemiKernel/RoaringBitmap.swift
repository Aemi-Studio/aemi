internal import AemiKernels

/// Compressed hybrid 32-bit integer bitmap (Samy Chambi, Daniel Lemire, Owen Kaser & Robert Godin,
/// Software: Practice & Experience 2016: *Better Bitmap Performance with Roaring Bitmaps*).
///
/// Partitions the `UInt32` universe into 65,536-value chunks keyed by the high 16 bits. Each chunk
/// adaptively stores either:
/// - a sorted `[UInt16]` array when cardinality `<= 4096` (2 bytes/element, compact for sparse sets), or
/// - a 1024-word (8 KiB) dense `[UInt64]` bitset when cardinality `> 4096` (1 bit/element, fast bitwise
///   `AND`/`OR` for dense sets).
public struct RoaringBitmap: Sendable, Equatable {
    private static let arrayThreshold = 4096

    private enum Container: Sendable, Equatable {
        case array([UInt16])
        case bitset([UInt64], count: Int)

        var count: Int {
            switch self {
                case .array(let a): a.count
                case .bitset(_, let c): c
            }
        }

        func contains(_ low: UInt16) -> Bool {
            switch self {
                case .array(let a):
                    var lo = 0
                    var hi = a.count
                    while lo < hi {
                        let mid = lo + ((hi - lo) >> 1)
                        if a[mid] < low { lo = mid + 1 } else { hi = mid }
                    }
                    return lo < a.count && a[lo] == low
                case .bitset(let words, _):
                    return (words[Int(low >> 6)] & (1 &<< UInt64(low & 63))) != 0
            }
        }

        mutating func insert(_ low: UInt16) -> Bool {
            switch self {
                case .array(var a):
                    var lo = 0
                    var hi = a.count
                    while lo < hi {
                        let mid = lo + ((hi - lo) >> 1)
                        if a[mid] < low { lo = mid + 1 } else { hi = mid }
                    }
                    if lo < a.count, a[lo] == low { return false }
                    if a.count < RoaringBitmap.arrayThreshold {
                        a.insert(low, at: lo)
                        self = .array(a)
                    } else {
                        var words = [UInt64](repeating: 0, count: 1024)
                        for v in a { words[Int(v >> 6)] |= 1 &<< UInt64(v & 63) }
                        words[Int(low >> 6)] |= 1 &<< UInt64(low & 63)
                        self = .bitset(words, count: a.count + 1)
                    }
                    return true
                case .bitset(var words, let c):
                    let wIdx = Int(low >> 6)
                    let mask: UInt64 = 1 &<< UInt64(low & 63)
                    if (words[wIdx] & mask) != 0 { return false }
                    words[wIdx] |= mask
                    self = .bitset(words, count: c + 1)
                    return true
            }
        }

        static func intersect(_ lhs: Container, _ rhs: Container) -> Container? {
            switch (lhs, rhs) {
                case (.array(let a), .array(let b)):
                    var out: [UInt16] = []
                    out.reserveCapacity(Swift.min(a.count, b.count))
                    var i = 0
                    var j = 0
                    while i < a.count, j < b.count {
                        if a[i] == b[j] {
                            out.append(a[i])
                            i += 1
                            j += 1
                        } else if a[i] < b[j] {
                            i += 1
                        } else {
                            j += 1
                        }
                    }
                    return out.isEmpty ? nil : .array(out)
                case (.array(let a), .bitset(let words, _)), (.bitset(let words, _), .array(let a)):
                    var out: [UInt16] = []
                    out.reserveCapacity(a.count)
                    for v in a where (words[Int(v >> 6)] & (1 &<< UInt64(v & 63))) != 0 {
                        out.append(v)
                    }
                    return out.isEmpty ? nil : .array(out)
                case (.bitset(let wa, _), .bitset(let wb, _)):
                    var words = [UInt64](repeating: 0, count: 1024)
                    let total: Int = words.withUnsafeMutableBufferPointer { dst in
                        wa.withUnsafeBufferPointer { pa in
                            wb.withUnsafeBufferPointer { pb in
                                guard let d = dst.baseAddress, let a = pa.baseAddress, let b = pb.baseAddress else {
                                    return 0
                                }
                                return unsafe AemiKernels.bitsetAndPopcount(dst: d, a: a, b: b, count: 1024)
                            }
                        }
                    }
                    guard total > 0 else { return nil }
                    if total <= RoaringBitmap.arrayThreshold {
                        return .array(materialize(words: words, count: total))
                    }
                    return .bitset(words, count: total)
            }
        }

        static func union(_ lhs: Container, _ rhs: Container) -> Container {
            switch (lhs, rhs) {
                case (.array(let a), .array(let b)):
                    var out: [UInt16] = []
                    out.reserveCapacity(a.count + b.count)
                    var i = 0
                    var j = 0
                    while i < a.count, j < b.count {
                        if a[i] == b[j] {
                            out.append(a[i])
                            i += 1
                            j += 1
                        } else if a[i] < b[j] {
                            out.append(a[i])
                            i += 1
                        } else {
                            out.append(b[j])
                            j += 1
                        }
                    }
                    while i < a.count {
                        out.append(a[i])
                        i += 1
                    }
                    while j < b.count {
                        out.append(b[j])
                        j += 1
                    }
                    if out.count <= RoaringBitmap.arrayThreshold { return .array(out) }
                    var words = [UInt64](repeating: 0, count: 1024)
                    for v in out { words[Int(v >> 6)] |= 1 &<< UInt64(v & 63) }
                    return .bitset(words, count: out.count)
                case (.array(let a), .bitset(var words, var count)), (.bitset(var words, var count), .array(let a)):
                    for v in a {
                        let wIdx = Int(v >> 6)
                        let mask: UInt64 = 1 &<< UInt64(v & 63)
                        if (words[wIdx] & mask) == 0 {
                            words[wIdx] |= mask
                            count += 1
                        }
                    }
                    return .bitset(words, count: count)
                case (.bitset(let wa, _), .bitset(let wb, _)):
                    var words = [UInt64](repeating: 0, count: 1024)
                    let total: Int = words.withUnsafeMutableBufferPointer { dst in
                        wa.withUnsafeBufferPointer { pa in
                            wb.withUnsafeBufferPointer { pb in
                                guard let d = dst.baseAddress, let a = pa.baseAddress, let b = pb.baseAddress else {
                                    return 0
                                }
                                return unsafe AemiKernels.bitsetOrPopcount(dst: d, a: a, b: b, count: 1024)
                            }
                        }
                    }
                    return .bitset(words, count: total)
            }
        }

        private static func materialize(words: [UInt64], count: Int) -> [UInt16] {
            var out: [UInt16] = []
            out.reserveCapacity(count)
            for (wi, word) in words.enumerated() where word != 0 {
                var w = word
                let base = UInt16(wi << 6)
                while w != 0 {
                    out.append(base &+ UInt16(w.trailingZeroBitCount))
                    w &= w &- 1
                }
            }
            return out
        }
    }

    private var chunks: [UInt16: Container] = [:]

    /// Total number of distinct `UInt32` values stored.
    public var cardinality: Int {
        chunks.values.reduce(0) { $0 + $1.count }
    }

    public var isEmpty: Bool { chunks.isEmpty }

    public init() {}

    /// Inserts `value`, returning `true` iff it was not previously present.
    @discardableResult
    public mutating func insert(_ value: UInt32) -> Bool {
        let hi = UInt16(truncatingIfNeeded: value >> 16)
        let lo = UInt16(truncatingIfNeeded: value)
        if chunks[hi] == nil {
            chunks[hi] = .array([lo])
            return true
        }
        return chunks[hi]!.insert(lo)
    }

    /// Returns `true` iff `value` is present.
    public func contains(_ value: UInt32) -> Bool {
        let hi = UInt16(truncatingIfNeeded: value >> 16)
        let lo = UInt16(truncatingIfNeeded: value)
        return chunks[hi]?.contains(lo) ?? false
    }

    /// Returns a new bitmap containing the set intersection of `self` and `other`.
    public func intersection(_ other: RoaringBitmap) -> RoaringBitmap {
        var result = RoaringBitmap()
        let (smaller, larger) = chunks.count <= other.chunks.count ? (chunks, other.chunks) : (other.chunks, chunks)
        for (hi, c1) in smaller {
            if let c2 = larger[hi], let inter = Container.intersect(c1, c2) {
                result.chunks[hi] = inter
            }
        }
        return result
    }

    /// Returns a new bitmap containing the set union of `self` and `other`.
    public func union(_ other: RoaringBitmap) -> RoaringBitmap {
        var result = self
        for (hi, c2) in other.chunks {
            if let c1 = result.chunks[hi] {
                result.chunks[hi] = Container.union(c1, c2)
            } else {
                result.chunks[hi] = c2
            }
        }
        return result
    }

    /// Visits every stored `UInt32` in ascending order.
    public func forEach(_ body: (UInt32) -> Void) {
        let keys = chunks.keys.sorted()
        for hi in keys {
            guard let container = chunks[hi] else { continue }
            let base = UInt32(hi) << 16
            switch container {
                case .array(let a):
                    for lo in a { body(base | UInt32(lo)) }
                case .bitset(let words, _):
                    for (wi, word) in words.enumerated() where word != 0 {
                        var w = word
                        let wordBase = base | UInt32(wi << 6)
                        while w != 0 {
                            body(wordBase | UInt32(w.trailingZeroBitCount))
                            w &= w &- 1
                        }
                    }
            }
        }
    }

    /// Returns `true` iff `self` and `other` share no elements.
    public func isDisjoint(with other: RoaringBitmap) -> Bool {
        intersection(other).isEmpty
    }

    /// Returns `true` iff every element in `self` is also in `other`.
    public func isSubset(of other: RoaringBitmap) -> Bool {
        if cardinality > other.cardinality { return false }
        return intersection(other).cardinality == cardinality
    }
}
