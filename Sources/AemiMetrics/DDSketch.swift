#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// Fast, fully-mergeable quantile sketch with bounded relative error (Masson, Rim & Lee, VLDB 2019).
///
/// Guarantees that for any quantile `q in [0, 1]` over positive values (e.g., request durations,
/// frame times, token latencies spanning microseconds to minutes), the estimated value `x_hat`
/// satisfies `|x_hat - x_true| <= alpha * x_true` (default `alpha = 0.01`, i.e., ±1% relative error).
///
/// Unlike static Prometheus buckets, `DDSketch` needs no hand-tuned bucket boundaries and merges
/// losslessly across sharded threads (`merge(_:)` is exact addition of aligned log-scale bins).
public struct DDSketch: Sendable, Equatable {
    /// Relative accuracy parameter `alpha in (0, 1)` (default `0.01` = ±1%).
    public let relativeAccuracy: Double
    /// Multiplicative bucket base `gamma = (1 + alpha) / (1 - alpha)`.
    private let gamma: Double
    /// Precomputed `1 / ln(gamma)` for $O(1)$ bucket indexing.
    private let invLogGamma: Double
    /// Sparse map of log-scale bucket index -> sample count.
    private var positiveBins: [Int: UInt64] = [:]
    /// Count of samples `<= zeroThreshold` (including exact zero).
    private var zeroCount: UInt64 = 0
    /// Minimum threshold mapped into the zero bucket.
    private let zeroThreshold: Double
    /// Total samples recorded.
    public private(set) var count: UInt64 = 0
    /// Exact observed minimum & maximum for exact p0/p100 bounds.
    public private(set) var minValue: Double = .infinity
    public private(set) var maxValue: Double = -.infinity

    /// Creates a `DDSketch` with relative error bound `relativeAccuracy` (clamped to `[1e-4, 0.5]`).
    public init(relativeAccuracy: Double = 0.01, zeroThreshold: Double = 1e-9) {
        let alpha = Swift.min(Swift.max(relativeAccuracy, 1e-4), 0.5)
        self.relativeAccuracy = alpha
        let g = (1.0 + alpha) / (1.0 - alpha)
        self.gamma = g
        self.invLogGamma = 1.0 / log(g)
        self.zeroThreshold = Swift.max(zeroThreshold, 1e-15)
    }

    /// Records one non-negative sample in $O(1)$ time (NaN / negative values are ignored).
    @inline(__always)
    public mutating func add(_ value: Double, weight: UInt64 = 1) {
        guard weight > 0, value.isFinite, value >= 0 else { return }
        count &+= weight
        if value < minValue { minValue = value }
        if value > maxValue { maxValue = value }
        if value <= zeroThreshold {
            zeroCount &+= weight
        } else {
            let idx = Int(ceil(log(value) * invLogGamma))
            positiveBins[idx, default: 0] &+= weight
        }
    }

    /// Merges another `DDSketch` (with identical `relativeAccuracy`) losslessly into `self`.
    public mutating func merge(_ other: DDSketch) {
        guard other.count > 0, other.relativeAccuracy == relativeAccuracy else { return }
        count &+= other.count
        zeroCount &+= other.zeroCount
        if other.minValue < minValue { minValue = other.minValue }
        if other.maxValue > maxValue { maxValue = other.maxValue }
        for (idx, c) in other.positiveBins {
            positiveBins[idx, default: 0] &+= c
        }
    }

    /// Returns the estimated value at quantile `q in [0, 1]` (e.g., `0.50`, `0.95`, `0.99`), or `nil` if empty.
    public func quantile(_ q: Double) -> Double? {
        guard count > 0, q.isFinite else { return nil }
        let clamped = Swift.min(Swift.max(q, 0.0), 1.0)
        if clamped == 0.0 { return minValue }
        if clamped == 1.0 { return maxValue }

        let targetRank = clamped * Double(count - 1)
        if targetRank < Double(zeroCount) { return 0.0 }

        var cumulative = Double(zeroCount)
        for idx in positiveBins.keys.sorted() {
            cumulative += Double(positiveBins[idx] ?? 0)
            if cumulative > targetRank {
                let raw = (2.0 * pow(gamma, Double(idx))) / (gamma + 1.0)
                return Swift.min(Swift.max(raw, minValue), maxValue)
            }
        }
        return maxValue
    }
}
