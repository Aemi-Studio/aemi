internal import Synchronization

/// Runs an action once calls stop coming: each call starts the wait over, and only the last call's action runs, `delay`
/// after it, on `clock`.
///
/// For work a burst of events should do once: saving after typing stops, reloading after files stop changing. A call
/// that comes while an action runs does not cancel it; it waits its own `delay` and runs after.
///
/// Tasks start through `taskProvider`, so a test settles them with a `TaskProviderSpy`, and the wait is the clock's, so a
/// test advances a test clock past it instead of waiting.
///
/// ```swift
/// let save = Debouncer(delay: .milliseconds(500))
/// save { await document.write() }   // on every keystroke
/// ```
public final class Debouncer<C: Clock>: Sendable {
    private struct State {
        var generation = 0
        var pending: Task<Void, Never>?
    }

    private let delay: C.Duration
    private let clock: C
    private let taskProvider: any TaskProvider
    private let state = Mutex(State())

    /// A debouncer whose actions run `delay` after the last call, on `clock`.
    public init(delay: C.Duration, clock: C, taskProvider: any TaskProvider = LiveTaskProvider()) {
        self.delay = delay
        self.clock = clock
        self.taskProvider = taskProvider
    }

    /// Schedules `action` to run `delay` from now, in place of any action still waiting.
    public func callAsFunction(_ action: @escaping @Sendable () async -> Void) {
        let (generation, previous) = state.withLock { state in
            state.generation += 1
            return (state.generation, state.pending)
        }
        previous?.cancel()
        let delay = delay
        let clock = clock
        let task = taskProvider.task { [weak self] in
            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            guard let self, claim(generation) else { return }
            await action()
        }
        state.withLock { state in
            if state.generation == generation { state.pending = task }
        }
    }

    /// Drops the action still waiting, if any; one already running goes on.
    public func cancel() {
        let pending = state.withLock { state in
            state.generation += 1
            defer { state.pending = nil }
            return state.pending
        }
        pending?.cancel()
    }

    /// Whether `generation` is still the last call's; if so its task stops being the pending one, so a later call does not
    /// cancel the action it is about to run.
    private func claim(_ generation: Int) -> Bool {
        state.withLock { state in
            guard state.generation == generation else { return false }
            state.pending = nil
            return true
        }
    }
}

extension Debouncer where C == ContinuousClock {
    /// A debouncer on a `ContinuousClock`.
    public convenience init(delay: Duration, taskProvider: any TaskProvider = LiveTaskProvider()) {
        self.init(delay: delay, clock: ContinuousClock(), taskProvider: taskProvider)
    }
}
