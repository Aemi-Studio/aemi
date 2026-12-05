//
//  Supervisor.swift
//  AemiRuntime
//
//  Hierarchical OTP-style in-process supervision tree actor (Joe Armstrong, KTH 2003;
//  Candea et al., Microreboot, OSDI 2004).
//
//  - Supports `.oneForOne`, `.oneForAll`, and `.restForOne` strategies over ordered child specs.
//  - Enforces a sliding-window ``RestartIntensity`` budget (Armstrong §4.5): when exceeded, tears
//    down all remaining children in reverse startup order and emits `.escalated`.
//  - Routes every child task through an injected ``TaskProvider`` and measures windows / sleeps via
//    injected clock seams so tests run deterministically with `TestClock` and `TaskProviderSpy`.
//  - Supports passive lifecycle monitors (`monitor()`, Erlang `erlang:monitor/2` analog).
//

internal import Synchronization

/// OTP-style supervision tree managing an ordered list of restartable Swift tasks.
public actor Supervisor {
    /// Current lifecycle state of the supervisor itself.
    public enum State: Sendable, Equatable {
        case idle
        case running
        case escalated(trigger: String)
        case stopped
    }

    private struct ChildSlot {
        let spec: SupervisorChildSpec
        var generation: Int = 0
        var restarts: Int = 0
        var task: Task<Void, Never>?
        var retired: Bool = false
    }

    private let strategy: SupervisionStrategy
    private let intensity: RestartIntensity
    private let taskProvider: any TaskProvider
    private let now: MonotonicNanosecondsProvider
    private let sleep: @Sendable (Duration) async throws -> Void
    private let onEscalation: (@Sendable (String, RestartIntensity) async -> Void)?

    private var slots: [ChildSlot]
    private var tracker: RestartIntensityTracker
    private var state: State = .idle
    private var nextMonitorID: UInt64 = 1
    private var monitors: [UInt64: AsyncStream<SupervisorEvent>.Continuation] = [:]

    /// Creates a supervisor for an ordered list of child specifications.
    ///
    /// - Parameters:
    ///   - strategy: restart blast-radius strategy (`.oneForOne`, `.oneForAll`, `.restForOne`).
    ///   - intensity: sliding-window restart budget before escalating upward.
    ///   - children: ordered child specifications (started first-to-last, stopped last-to-first).
    ///   - taskProvider: spawns child tasks (inject `TaskProviderSpy` in tests).
    ///   - now: monotonic nanosecond clock for the restart-intensity sliding window.
    ///   - sleep: sleep function for restart backoffs (inject virtual clock sleep in tests).
    ///   - onEscalation: optional callback invoked when restart intensity is exceeded.
    public init(
        strategy: SupervisionStrategy = .oneForOne,
        intensity: RestartIntensity = RestartIntensity(),
        children: [SupervisorChildSpec],
        taskProvider: any TaskProvider = LiveTaskProvider(),
        now: @escaping MonotonicNanosecondsProvider = LiveClock.monotonicNanoseconds,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        },
        onEscalation: (@Sendable (String, RestartIntensity) async -> Void)? = nil
    ) {
        self.strategy = strategy
        self.intensity = intensity
        self.taskProvider = taskProvider
        self.now = now
        self.sleep = sleep
        self.onEscalation = onEscalation
        self.slots = children.map { ChildSlot(spec: $0) }
        self.tracker = RestartIntensityTracker(intensity: intensity)
    }

    /// Current lifecycle state of this supervisor.
    public var currentState: State { state }

    /// Snapshot of every child's generation, restart count, and liveness.
    public func statuses() -> [SupervisorChildStatus] {
        slots.map { slot in
            SupervisorChildStatus(
                id: slot.spec.id,
                restart: slot.spec.restart,
                generation: slot.generation,
                restarts: slot.restarts,
                running: slot.task != nil
            )
        }
    }

    /// Subscribes a bounded passive monitor stream for lifecycle events (Erlang `monitor/2`).
    public func monitor(bufferLimit: Int = 128) -> AsyncStream<SupervisorEvent> {
        let id = nextMonitorID
        nextMonitorID &+= 1
        let (stream, continuation) = AsyncStream.makeStream(
            of: SupervisorEvent.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferLimit))
        )
        monitors[id] = continuation
        continuation.onTermination = { [weak self] _ in
            guard let self else {
                return
            }
            self.taskProvider.task {
                await self.removeMonitor(id)
            }
        }
        return stream
    }

    /// Starts all children in declaration order. Idempotent if already running.
    public func start() {
        guard state == .idle else {
            return
        }
        state = .running
        for index in slots.indices {
            spawnChild(at: index)
        }
    }

    /// Stops all children in reverse startup order and waits for every task to settle.
    public func stop() async {
        guard state != .stopped else {
            return
        }
        state = .stopped
        await cancelAndAwait(indices: Array(slots.indices.reversed()))
        emit(.stopped)
        finishMonitors()
    }

    /// Dynamically adds a child to a running or idle supervisor and starts it immediately.
    /// Returns `false` if the supervisor is stopped/escalated or a child with `spec.id` already exists.
    @discardableResult
    public func addChild(_ spec: SupervisorChildSpec) -> Bool {
        guard state == .running || state == .idle else {
            return false
        }
        guard !slots.contains(where: { $0.spec.id == spec.id }) else {
            return false
        }
        let index = slots.count
        slots.append(ChildSlot(spec: spec))
        if state == .running {
            spawnChild(at: index)
        }
        return true
    }

    // MARK: - Internals

    private func spawnChild(at index: Int) {
        guard index < slots.count, state == .running else {
            return
        }
        slots[index].generation &+= 1
        let generation = slots[index].generation
        let spec = slots[index].spec
        let childID = spec.id
        emit(.started(id: childID, generation: generation))

        let task = taskProvider.task { [weak self] in
            let reason: ChildExitReason
            do {
                try await spec.run()
                reason = Task.isCancelled ? .cancelled : .normal
            } catch is CancellationError {
                reason = .cancelled
            } catch {
                reason = .failed(String(describing: error))
            }
            // If cancelled by the supervisor (`cancelAndAwait`), return immediately without calling
            // back into `self` so `await task.value` inside `cancelAndAwait` cannot deadlock against
            // the supervisor actor!
            guard reason != .cancelled, let self else {
                return
            }
            self.taskProvider.task {
                await self.handleExit(childID: childID, generation: generation, reason: reason)
            }
        }
        slots[index].task = task
    }

    private func handleExit(childID: String, generation: Int, reason: ChildExitReason) async {
        guard let index = slots.firstIndex(where: { $0.spec.id == childID }),
            slots[index].generation == generation
        else {
            return
        }
        slots[index].task = nil
        emit(.exited(id: childID, generation: generation, reason: reason))

        guard state == .running else {
            return
        }
        guard shouldRestart(policy: slots[index].spec.restart, reason: reason) else {
            slots[index].retired = true
            return
        }

        // Check sliding-window restart intensity (Armstrong 2003 §4.5).
        guard tracker.recordCrash(at: now()) else {
            state = .escalated(trigger: childID)
            await cancelAndAwait(indices: Array(slots.indices.reversed()))
            emit(.escalated(trigger: childID, intensity: intensity))
            finishMonitors()
            if let onEscalation {
                await onEscalation(childID, intensity)
            }
            return
        }

        let affected = affectedIndices(forTrigger: index)
        let restartIDs = affected.map { slots[$0].spec.id }
        emit(.restarting(trigger: childID, ids: restartIDs))

        // Terminate affected siblings in reverse order before restarting forward.
        let toCancel = affected.filter { $0 != index }.reversed()
        await cancelAndAwait(indices: Array(toCancel))
        guard state == .running else {
            return
        }

        let delay = backoffDelay(for: slots[index])
        if delay > .zero {
            try? await sleep(delay)
        }
        guard state == .running else {
            return
        }

        for target in affected where !slots[target].retired {
            slots[target].restarts &+= 1
            spawnChild(at: target)
        }
    }

    private func shouldRestart(policy: ChildRestartPolicy, reason: ChildExitReason) -> Bool {
        switch policy {
            case .permanent:
                return reason != .cancelled
            case .transient:
                if case .failed = reason {
                    return true
                }
                return false
            case .temporary:
                return false
        }
    }

    private func affectedIndices(forTrigger index: Int) -> [Int] {
        switch strategy {
            case .oneForOne:
                return [index]
            case .oneForAll:
                return Array(slots.indices)
            case .restForOne:
                return Array(index ..< slots.count)
        }
    }

    private func backoffDelay(for slot: ChildSlot) -> Duration {
        guard slot.spec.initialBackoff > .zero else {
            return .zero
        }
        let shift = min(slot.restarts, 10)
        let factor = Int64(1) << shift
        let baseNanos = slot.spec.initialBackoff.monotonicNanoseconds
        let maxNanos = slot.spec.maxBackoff.monotonicNanoseconds
        let (scaled, overflow) = baseNanos.multipliedReportingOverflow(by: factor)
        let clamped = overflow ? maxNanos : min(scaled, maxNanos)
        return .nanoseconds(clamped)
    }

    private func cancelAndAwait(indices: [Int]) async {
        var pending: [(task: Task<Void, Never>, timeout: Duration?)] = []
        for idx in indices where idx < slots.count {
            if let task = slots[idx].task {
                slots[idx].task = nil
                task.cancel()
                pending.append((task, slots[idx].spec.shutdownTimeout))
            }
        }
        for entry in pending {
            if let timeout = entry.timeout {
                let done = Atomic<Bool>(false)
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let complete: @Sendable () -> Void = {
                        if done.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing)
                            .exchanged
                        {
                            continuation.resume()
                        }
                    }
                    let childTask = entry.task
                    let sleepFn = self.sleep
                    let provider = self.taskProvider
                    let timerTask = provider.task {
                        try? await sleepFn(timeout)
                        complete()
                    }
                    _ = provider.task {
                        await childTask.value
                        timerTask.cancel()
                        complete()
                    }
                }
            } else {
                await entry.task.value
            }
        }
    }

    private func emit(_ event: SupervisorEvent) {
        for continuation in monitors.values {
            continuation.yield(event)
        }
    }

    private func removeMonitor(_ id: UInt64) {
        monitors.removeValue(forKey: id)
    }

    private func finishMonitors() {
        let all = Array(monitors.values)
        monitors.removeAll()
        for continuation in all {
            continuation.finish()
        }
    }
}
