//
//  VegasConcurrencyController.swift
//  AemiRuntime
//
//  Adaptive concurrency limiter grounded in TCP Vegas (Brakmo & Peterson, IEEE JSAC 1995) and
//  server-driven queueing-delay overload control (Cho et al., Breakwater, OSDI 2020; Little's Law).
//
//  Instead of requiring operators to guess a static `maxInflight` ceiling that breaks when hardware
//  or downstream latency shifts, the controller tracks the minimum observed RTT (`minRTT`,
//  periodically probed to adapt to baseline shifts) and estimates standing queue depth:
//      queueSize = limit * (1 - minRTT / currentRTT)
//  - `queueSize < alpha`: additive increase (+1) — server has headroom.
//  - `queueSize > beta`: additive/multiplicative decrease — standing queue is forming, shed early
//    before p99 collapses.
//  - Dropped/failed sample: multiplicative decrease (`limit * backoffRatio`).
//

/// Pure, lock-free-friendly Vegas AIMD adaptive concurrency limit state machine.
public struct VegasConcurrencyController: Sendable, Equatable {
    /// Minimum allowed concurrency ceiling.
    public let minLimit: Int
    /// Maximum allowed concurrency ceiling.
    public let maxLimit: Int
    /// Lower queue threshold below which the limit increases additively (TCP Vegas `alpha`).
    public let alpha: Double
    /// Upper queue threshold above which the limit decreases (TCP Vegas `beta`).
    public let beta: Double
    /// Multiplicative decrease factor on explicit error/drop feedback (e.g. `0.75`).
    public let backoffRatio: Double
    /// Number of samples between gentle `minRTT` probes so baseline latency increases can adapt.
    public let probeInterval: Int

    /// Current adaptive concurrency ceiling (clamped to `minLimit ... maxLimit`).
    public private(set) var limit: Int
    /// Lowest RTT observed in the current probe window (nanoseconds), or `0` before first sample.
    public private(set) var minRTTNanos: Int64 = 0
    private var fractionalLimit: Double
    private var sampleCount: Int = 0

    /// Creates a Vegas adaptive concurrency controller.
    public init(
        initialLimit: Int = 64,
        minLimit: Int = 8,
        maxLimit: Int = 4_096,
        alpha: Double = 3.0,
        beta: Double = 6.0,
        backoffRatio: Double = 0.75,
        probeInterval: Int = 256
    ) {
        let clampedMin = max(1, minLimit)
        let clampedMax = max(clampedMin, maxLimit)
        let clampedInit = min(max(clampedMin, initialLimit), clampedMax)
        self.minLimit = clampedMin
        self.maxLimit = clampedMax
        self.alpha = max(0.5, alpha)
        self.beta = max(self.alpha + 0.5, beta)
        self.backoffRatio = min(max(0.1, backoffRatio), 0.95)
        self.probeInterval = max(16, probeInterval)
        self.limit = clampedInit
        self.fractionalLimit = Double(clampedInit)
    }

    /// Feeds one completed request's round-trip / sojourn duration and returns the updated limit.
    ///
    /// - Parameters:
    ///   - rtt: observed request processing duration.
    ///   - inFlight: concurrent requests active when this sample completed.
    ///   - didDrop: `true` if the downstream timed out or signaled overload (triggers multiplicative backoff).
    /// - Returns: The updated adaptive concurrency limit clamped to `minLimit ... maxLimit`.
    @discardableResult
    public mutating func recordSample(
        rtt: Duration,
        inFlight: Int,
        didDrop: Bool = false
    ) -> Int {
        let rttNanos = max(1, rtt.monotonicNanoseconds)
        sampleCount &+= 1

        if didDrop {
            fractionalLimit = max(Double(minLimit), fractionalLimit * backoffRatio)
            limit = Int(fractionalLimit.rounded(.down))
            return limit
        }

        if minRTTNanos == 0 || rttNanos < minRTTNanos {
            minRTTNanos = rttNanos
        } else if sampleCount % probeInterval == 0 {
            // Gently relax minRTT upward so genuine baseline shifts do not permanently pin limit low.
            minRTTNanos = minRTTNanos + max(1, (rttNanos - minRTTNanos) / 8)
        }

        let estimatedQueue = fractionalLimit * (1.0 - Double(minRTTNanos) / Double(rttNanos))
        if estimatedQueue < alpha {
            // Only probe upward when traffic is actually exercising a meaningful share of the limit.
            if inFlight * 2 >= limit {
                fractionalLimit = min(Double(maxLimit), fractionalLimit + 1.0)
            }
        } else if estimatedQueue > beta {
            fractionalLimit = max(Double(minLimit), fractionalLimit - 1.0)
        }
        limit = min(max(minLimit, Int(fractionalLimit.rounded())), maxLimit)
        return limit
    }
}
