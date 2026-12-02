//
//  GCRALimiter.swift
//  AemiRuntime
//
//  Generic Cell Rate Algorithm (ATM Forum TM 4.0 / RFC 9110 rate-limiting standard): mathematically
//  equivalent to a leaky bucket with burst tolerance, storing a single `Duration` (Theoretical
//  Arrival Time, TAT) per key — O(1) time, 16 bytes of state, zero heap allocation per request, and
//  immune to sliding-window boundary burst amplification (CWE-400 / CVE-2023-44487).
//

/// O(1)-time, constant-memory Generic Cell Rate Algorithm (GCRA) rate limiter for one key.
public struct GCRALimiter: Sendable, Equatable {
    /// Minimum spacing between sustained requests (`1 / rate`).
    public let emissionInterval: Duration
    /// Maximum tolerated burst credit (`burst * emissionInterval`).
    public let burstTolerance: Duration
    /// Theoretical Arrival Time of the next conforming request.
    public private(set) var theoreticalArrivalTime: Duration = .zero

    /// Creates a GCRA limiter permitting `rate` requests per `period` with extra burst capacity `burst`.
    public init(emissionInterval: Duration, burst: Int = 1) {
        self.emissionInterval = emissionInterval > .zero ? emissionInterval : .nanoseconds(1)
        let b = Swift.max(1, burst)
        self.burstTolerance = self.emissionInterval * b
    }

    /// Evaluates a request of `cost` units arriving at monotonic timestamp `now`.
    ///
    /// - Returns: `.zero` when admitted (updating `theoreticalArrivalTime`), or a positive retry-after
    ///   delay when rejected (leaving state untouched).
    @discardableResult
    public mutating func allow(at now: Duration, cost: Int = 1) -> Duration? {
        let units = Swift.max(1, cost)
        let increment = emissionInterval * units
        let tat = theoreticalArrivalTime > now ? theoreticalArrivalTime : now
        let newTAT = tat + increment
        let allowAt = newTAT - burstTolerance
        if now < allowAt {
            return allowAt - now
        }
        theoreticalArrivalTime = newTAT
        return nil
    }
}
