//
//  RestartIntensity.swift
//  AemiRuntime
//
//  Sliding-window restart intensity budget grounded in Joe Armstrong's OTP supervision model
//  ("Making reliable distributed systems in the presence of software errors", KTH 2003, §4.5).
//
//  If a supervised child (or group) exceeds `maxRestarts` within `window`, restarting it again
//  cannot heal the systemic fault — the supervisor stops the subtree and escalates upward.
//

/// Sliding-window restart budget bounding how many crashes are tolerated within a window before
/// escalating to the parent supervisor (Armstrong 2003 §4.5).
public struct RestartIntensity: Sendable, Equatable, Hashable, Codable {
    /// Maximum restarts permitted inside `window` before intensity is exceeded.
    ///
    /// Zero means any crash immediately trips escalation without a restart.
    public var maxRestarts: Int
    /// Sliding window duration over which crash timestamps are counted.
    public var window: Duration

    /// Creates a restart intensity budget.
    public init(maxRestarts: Int = 3, window: Duration = .seconds(5)) {
        self.maxRestarts = max(0, maxRestarts)
        self.window = window > .zero ? window : .nanoseconds(1)
    }
}

/// Deterministic sliding-window tracker evaluating a ``RestartIntensity`` budget against a
/// monotonic nanosecond clock.
public struct RestartIntensityTracker: Sendable, Equatable {
    /// Configured budget.
    public let intensity: RestartIntensity
    private var timestamps: [MonotonicNanoseconds] = []

    /// Creates a fresh tracker for `intensity`.
    public init(intensity: RestartIntensity) {
        self.intensity = intensity
    }

    /// Number of crashes currently retained inside the active sliding window.
    public var recentCount: Int { timestamps.count }

    /// Records a crash at monotonic timestamp `now` and returns `true` if a restart is permitted
    /// within the intensity budget, or `false` if the budget is exceeded and escalation must fire.
    public mutating func recordCrash(at now: MonotonicNanoseconds) -> Bool {
        let cutoff = now &- intensity.window.monotonicNanoseconds
        timestamps.removeAll { $0 <= cutoff }
        guard timestamps.count < intensity.maxRestarts else {
            return false
        }
        timestamps.append(now)
        return true
    }

    /// Clears recorded crash history (e.g. after a supervisor resets its state).
    public mutating func reset() {
        timestamps.removeAll(keepingCapacity: true)
    }
}
