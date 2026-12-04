private import AemiKernel
public import Dispatch  // DispatchQoS.QoSClass appears in the public init signature
private import Synchronization

#if canImport(Darwin)
    private import Darwin
#elseif canImport(Glibc)
    private import Glibc
#elseif canImport(Musl)
    private import Musl
#endif

/// A bounded pool of dedicated OS threads that run BLOCKING work off Swift's cooperative thread
/// pool, bridging each result back to `async`.
///
/// ## Why this exists
/// Some library calls are synchronous AND blocking — they park the calling thread (a B-tree walk
/// that faults `mmap` pages, a `read(2)`, a `writeSync`). Running one directly from an `async`
/// context blocks a cooperative-pool thread, and that pool has only ~`processorCount` threads, so
/// a handful of concurrent blocking calls can starve every UNRELATED task in the process — a
/// forward-progress violation. This pool moves each blocking call onto one of `width` dedicated
/// threads it owns, so the cooperative pool keeps running.
///
/// ## Correctness
/// The wakeup is a counting `DispatchSemaphore` signalled exactly once per enqueue and waited
/// exactly once per popped job — one-to-one accounting that is **lost-wakeup-free** regardless of
/// enqueue/drain interleaving (the mistake a hand-rolled condition variable invites). `shutdown()`
/// **joins** every worker (each signals an exit semaphore) before returning, so the owner can
/// release the pool with no thread still touching it. The `run` queue is bounded (`maxDepth`), so a
/// producer faster than the pool drains cannot grow memory without limit — the `TaskExecutor.enqueue`
/// path is *necessarily* exempt from that bound (the runtime cannot be back-pressured through a
/// scheduling callback without stranding the job); see ``enqueue(_:)``.
///
/// ## Use
/// `await pool.run { blockingCall() }` runs the closure on a pool thread and suspends the caller
/// until it returns (or throws). Cancelling the awaiting task BEFORE its job starts removes the job
/// and throws `CancellationError` — a job already running cannot be interrupted, the blocking call
/// must finish. The pool also conforms to `TaskExecutor`, so
/// `await withTaskExecutorPreference(pool) { blockingCall() }` is an alternative that keeps the
/// `width` concurrency bound while integrating natively with structured-concurrency cancellation.
///
/// Generalizes the single-thread `ADDBCore.WriterThread` (same 1:1-semaphore + real-join
/// discipline) to `width` threads, so an async database façade can offload its blocking reads
/// without hand-rolling — and getting wrong — a thread pool. The owner MUST call `shutdown()`
/// (e.g. from its `close()` / `deinit`): the worker threads keep the pool alive until then.
public final class BlockingOffloadPool: Sendable {
    /// Why a `run` submission was refused.
    public enum SubmissionError: Error, Sendable {
        /// `shutdown()` has been called; the pool no longer accepts work.
        case poolShuttingDown
        /// The queue already holds `maxDepth` jobs; the caller should shed load / back off.
        case queueFull(maxDepth: Int)
    }

    /// One unit of work. The job is handed to exactly one worker (or, for the cancel path, removed under
    /// the lock before the worker can take it), so it never runs concurrently with itself — the same
    /// discipline as `WriterThread.Job`. Its closures capture only `Sendable` values (a
    /// `CheckedContinuation` and the caller's `@Sendable` body, or an `UnownedJob` and its executor),
    /// so the conformance is compiler-checked. Internal (not private) so tests can drive ``submit(_:)``.
    struct Job: Sendable {
        let id: UInt64
        let work: @Sendable () -> Void  // run the unit of work (body+resume, or an ExecutorJob)
        let cancel: (@Sendable () -> Void)?  // resume the continuation with CancellationError (run<T> only)
    }
    /// The pending jobs, first in first out. Taking the first job must not shift the rest (an `Array`'s
    /// `removeFirst()` is O(n) under the lock, and the executor path has no depth bound, so draining a
    /// burst of n jobs cost O(n²)): a ``RingQueue`` takes it in O(1) and clears the slot at once, so
    /// its closures are released.
    private struct JobQueue {
        private var jobs = RingQueue<Job>()

        /// The number of jobs waiting for a worker.
        var count: Int { jobs.count }

        mutating func append(_ job: Job) { jobs.append(job) }

        mutating func popFirst() -> Job? { jobs.popFirst() }

        /// Remove the job `id` if no worker has taken it yet (a linear search, on the cancel path only).
        mutating func remove(id: UInt64) -> Job? { jobs.removeFirst { $0.id == id } }
    }
    private struct State {
        var queue = JobQueue()
        var stopping = false
        var nextID: UInt64 = 0
    }

    private let state = Mutex(State())

    /// How many jobs wait for a worker: a test knows a job is queued instead of guessing how long it takes.
    var queuedCount: Int { state.withLock { $0.queue.count } }
    /// Counting wakeup: signalled 1:1 per accepted enqueue and per stop-wake; waited once per loop
    /// turn. One-to-one accounting is what makes wakeups lost-wakeup-free (cf. `WriterThread`).
    private let wakeup = DispatchSemaphore(value: 0)
    /// A worker signals this exactly once as it exits, so `shutdown` can join all `width` of them.
    private let exited = DispatchSemaphore(value: 0)
    private let width: Int
    private let maxDepth: Int

    /// Create a pool of `width` dedicated worker threads (floored at 1).
    /// - Parameters:
    ///   - width: worker-thread count = the maximum number of concurrent blocking calls.
    ///   - maxDepth: `run` queue cap; submissions beyond it throw `SubmissionError.queueFull`.
    ///   - qualityOfService: scheduling class for the worker threads. Blocking work a caller is
    ///     awaiting wants `.userInitiated` (the default, matching `WriterThread`); a background
    ///     consumer can lower it.
    ///
    /// The workers are detached POSIX threads (``LargeStack/spawn(stackSize:_:)``), not Foundation's `Thread`, so the
    /// pool links no Foundation: on Linux that would bring `FoundationInternationalization` and its bundled ICU.
    public init(width: Int, maxDepth: Int = 1024, qualityOfService: DispatchQoS.QoSClass = .userInitiated) {
        self.width = max(1, width)
        self.maxDepth = max(1, maxDepth)
        var started = 0
        for index in 0 ..< self.width {
            let name = "OffloadPool-\(index)"
            let spawned = LargeStack.spawn { [weak self] in
                Self.configureCurrentThread(name: name, qualityOfService: qualityOfService)
                self?.runLoop()
            }
            if spawned { started += 1 }
        }
        // A pool with no worker would suspend every caller forever; the OS refusing every thread is not recoverable.
        precondition(started > 0, "BlockingOffloadPool: no worker thread could be started")
    }

    /// On Darwin, names the calling worker and sets its scheduling class; Glibc does not expose thread naming to Swift.
    private static func configureCurrentThread(name: String, qualityOfService: DispatchQoS.QoSClass) {
        #if canImport(Darwin)
            _ = pthread_set_qos_class_self_np(qualityOfService.rawValue, 0)
            _ = name.withCString { unsafe pthread_setname_np($0) }
        #endif
    }

    /// Run `body` on a pool thread; suspend the caller until it returns or throws. Cancelling the
    /// awaiting task before the job starts removes it from the queue and throws `CancellationError`;
    /// a task ALREADY cancelled when `run` is entered is likewise honored (its `body` never runs).
    public func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let id = nextJobID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                let job = Job(
                    id: id,
                    work: { continuation.resume(with: Result { try body() }) },
                    cancel: { continuation.resume(throwing: CancellationError()) }
                )
                // A refused job never enters the queue, so `onCancel` can never find it: this branch
                // owns the (single) resume with no race against the removal path.
                if let refusal = submit(job) {
                    continuation.resume(throwing: refusal)
                }
            }
        } onCancel: {
            // Whoever removes the job from the queue under the lock owns resuming it exactly once;
            // if a worker already took it, `remove` finds nothing and the running job resumes.
            let job = state.withLock { $0.queue.remove(id: id) }
            job?.cancel?()
        }
    }

    private func nextJobID() -> UInt64 {
        state.withLock { state in
            let id = state.nextID
            state.nextID &+= 1
            return id
        }
    }

    /// Append `job` and wake a worker for it, or return why it was refused (`nil` == accepted):
    /// `CancellationError` when the submitting task is cancelled, else a ``SubmissionError``.
    ///
    /// Cancellation is checked HERE, under the lock `onCancel` takes, and not before it: `cancel()`
    /// sets the task's flag before it runs the handler, so either the handler finds the queued job and
    /// removes it, or this sees the flag and refuses. A check before taking the lock leaves a window in
    /// which the cancel lands after the check but before the append — the handler finds nothing to
    /// remove, and the job runs anyway. The same check covers a task already cancelled when `run` is
    /// entered, whose handler fired before the job existed.
    func submit(_ job: Job) -> (any Error)? {
        let refusal: (any Error)? = state.withLock { state in
            if Task.isCancelled { return CancellationError() }
            guard !state.stopping else { return SubmissionError.poolShuttingDown }
            guard state.queue.count < maxDepth else { return SubmissionError.queueFull(maxDepth: maxDepth) }
            state.queue.append(job)
            return nil
        }
        if refusal == nil { wakeup.signal() }
        return refusal
    }

    private func runLoop() {
        while true {
            wakeup.wait()
            let job = state.withLock { $0.queue.popFirst() }
            if let job {
                job.work()
            } else if state.withLock({ $0.stopping }) {
                exited.signal()
                return
            }
        }
    }

    /// Stop accepting work, drain already-queued jobs, and JOIN every worker before returning.
    /// Idempotent — only the first call performs the shutdown; later calls return immediately.
    public func shutdown() {
        let isFirstCall = state.withLock { state -> Bool in
            guard !state.stopping else { return false }
            state.stopping = true
            return true
        }
        guard isFirstCall else { return }
        for _ in 0 ..< width { wakeup.signal() }  // wake every worker so it observes `stopping`
        for _ in 0 ..< width { exited.wait() }  // join: await every worker's exit
    }
}

extension BlockingOffloadPool: TaskExecutor {
    /// `TaskExecutor` requirement: run a runtime job on a pool thread, so async work under
    /// `withTaskExecutorPreference(self)` executes here (width-bounded) instead of the cooperative
    /// pool.
    ///
    /// ## Why this path does NOT enforce `maxDepth`
    /// Unlike ``run(_:)`` (whose caller `admit` can refuse with `SubmissionError.queueFull` and shed
    /// load), `enqueue` is the Swift runtime's fire-and-forget scheduling callback: the runtime has
    /// ALREADY committed this job to this executor and offers no way to signal back-pressure or
    /// refusal. Dropping or bouncing the job would STRAND the owning task forever (it would never
    /// resume) — a forward-progress violation far worse than an over-deep queue. So the only safe
    /// overflow policy here is to **accept unconditionally**; `maxDepth` is therefore a bound on the
    /// ``run(_:)`` submission API only, not on the executor path. This is not a leak in practice:
    /// the depth of this queue is bounded by the number of live tasks the caller has placed under
    /// `withTaskExecutorPreference(self)`, which the caller controls. Running the job inline when
    /// "full" is deliberately NOT done — that would execute blocking work on the enqueuing
    /// (cooperative-pool) thread, reintroducing the exact starvation this pool exists to prevent.
    ///
    /// The one inline-run case is shutdown: once `stopping`, no worker will drain new jobs, so running
    /// inline is the only way to keep the task making progress instead of hanging. Never drops a job.
    public func enqueue(_ job: consuming ExecutorJob) {
        let unowned = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        let queued = state.withLock { state -> Bool in
            // Deliberately no `maxDepth` guard here (see the doc above): the runtime cannot be
            // back-pressured through `enqueue`, so refusing a job would strand its task. Only
            // `stopping` gates acceptance, and that path still runs the job (inline, below).
            guard !state.stopping else { return false }
            let id = state.nextID
            state.nextID &+= 1
            state.queue.append(Job(id: id, work: { unowned.runSynchronously(on: executor) }, cancel: nil))
            return true
        }
        if queued {
            wakeup.signal()
        } else {
            unowned.runSynchronously(on: executor)  // pool stopping: run inline, never drop (no hang)
        }
    }
}
