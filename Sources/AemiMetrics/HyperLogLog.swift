#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// HyperLogLog++ distinct-element cardinality sketch (Flajolet et al., AOFA 2007; Heule, Nunkesser
/// & Hall, EDBT 2013) with 64-bit hashes and LinearCounting small-range bias correction.
///
/// At default precision `p = 12` (4,096 registers = **4 KiB**), estimates cardinalities from `0` to
/// `10^9+` with ~1.6% standard error, $O(1)$ per observation, and exact lossless `merge(_:)`.
public struct HyperLogLog: Sendable, Equatable {
    /// Register index precision `p in 4...16` (`m = 1 << p` registers).
    public let precision: Int
    private var registers: ContiguousArray<UInt8>

    /// Creates an empty HyperLogLog sketch with `2^precision` 1-byte registers (default `p = 12`, 4 KiB).
    public init(precision: Int = 12) {
        let p = Swift.min(Swift.max(precision, 4), 16)
        self.precision = p
        self.registers = ContiguousArray(repeating: 0, count: 1 << p)
    }

    /// Observes a pre-hashed 64-bit digest (e.g., from `FoldHash` or `WyHash`).
    @inline(__always)
    public mutating func addHash(_ hash: UInt64) {
        let idx = Int(hash &>> UInt64(64 - precision))
        let shifted = (hash &<< UInt64(precision)) | (1 &<< UInt64(precision - 1))
        let rho = UInt8(shifted.leadingZeroBitCount + 1)
        if rho > registers[idx] { registers[idx] = rho }
    }

    /// Losslessly merges another `HyperLogLog` of the same precision (`max` per register).
    public mutating func merge(_ other: HyperLogLog) {
        guard other.precision == precision else { return }
        for i in 0 ..< registers.count where other.registers[i] > registers[i] {
            registers[i] = other.registers[i]
        }
    }

    /// Estimated number of distinct elements observed.
    public var estimate: Double {
        let m = Double(registers.count)
        let alpha: Double =
            switch registers.count {
                case 16: 0.673
                case 32: 0.697
                case 64: 0.709
                default: 0.7213 / (1.0 + 1.079 / m)
            }
        var sum = 0.0
        var zeros = 0
        for r in registers {
            sum += pow(2.0, -Double(r))
            if r == 0 { zeros += 1 }
        }
        let raw = alpha * m * m / sum
        // LinearCounting correction for small cardinalities (`raw <= 2.5 * m` and empty registers exist).
        if raw <= 2.5 * m, zeros > 0 {
            return m * log(m / Double(zeros))
        }
        return raw
    }
}

/// Conservative-update Count-Min Sketch for fixed-RAM heavy-hitter frequency estimation
/// (Cormode & Muthukrishnan, J. Algorithms 2005; Estan & Varghese 2002 conservative update).
///
/// Guarantees `estimate(x) >= trueCount(x)` in fixed `depth * width * 4` bytes (no unbounded key
/// dictionary -> immune to CWE-400 key-explosion attacks in rate limiters and telemetry!).
public struct CountMinSketch: Sendable, Equatable {
    public let width: Int
    public let depth: Int
    private let mask: UInt64
    private var table: ContiguousArray<UInt32>

    /// Creates a sketch with `width` rounded up to a power of two (default 1024 × 4 = 16 KiB).
    public init(width: Int = 1024, depth: Int = 4) {
        let req = Swift.max(16, width)
        let w = 1 << (Int.bitWidth - (req - 1).leadingZeroBitCount)
        let d = Swift.min(Swift.max(depth, 2), 8)
        self.width = w
        self.depth = d
        self.mask = UInt64(w - 1)
        self.table = ContiguousArray(repeating: 0, count: w * d)
    }

    /// Increments the frequency estimate of pre-hashed key `hash` using conservative update
    /// (only bumps counters equal to the current minimum, halving overestimation error!).
    public mutating func increment(hash: UInt64, by delta: UInt32 = 1) {
        let h1 = hash
        let h2 = (hash &>> 32) | 1
        var minVal = UInt32.max
        for row in 0 ..< depth {
            let col = Int((h1 &+ UInt64(row) &* h2) & mask)
            let v = table[row * width + col]
            if v < minVal { minVal = v }
        }
        let target = minVal.addingReportingOverflow(delta).overflow ? UInt32.max : (minVal + delta)
        for row in 0 ..< depth {
            let col = Int((h1 &+ UInt64(row) &* h2) & mask)
            let idx = row * width + col
            if table[idx] < target { table[idx] = target }
        }
    }

    /// Returns the upper-bound frequency estimate for pre-hashed key `hash`.
    public func estimate(hash: UInt64) -> UInt32 {
        let h1 = hash
        let h2 = (hash &>> 32) | 1
        var minVal = UInt32.max
        for row in 0 ..< depth {
            let col = Int((h1 &+ UInt64(row) &* h2) & mask)
            let v = table[row * width + col]
            if v < minVal { minVal = v }
        }
        return minVal
    }
}
