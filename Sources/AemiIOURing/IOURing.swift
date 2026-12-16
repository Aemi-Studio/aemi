#if canImport(Glibc) || canImport(Musl)
    internal import CAemiIOURing
    internal import Synchronization

    #if canImport(Glibc)
        internal import Glibc
    #else
        internal import Musl
    #endif

    /// Why a ring could not be created.
    public enum IOURingError: Error, Equatable, Sendable {
        /// The kernel has no io_uring, or forbids it (`ENOSYS`, `EPERM` under a seccomp filter or `kernel.io_uring_disabled`).
        case unavailable(errno: Int32)
    }

    /// A readiness-oriented io_uring: one-shot `POLL_ADD`, `ASYNC_CANCEL` and `NOP` over the raw system calls (no liburing, so it builds
    /// for glibc and musl alike). The submission side is safe to call from any thread; reaping completions is for one loop thread.
    ///
    /// Submissions made on the loop thread are **batched**: they are only published, and the loop's next ``wait(block:)`` hands them to the
    /// kernel in the same `io_uring_enter` that waits, so a turn that re-arms N descriptors costs one system call, where `epoll_ctl` costs
    /// N+1. A submission from another thread (``submitNow()``) enters immediately.
    // Safety: every mutable field is behind `lock`, except `ringPointer` (immutable) and the completion side (loop thread only).
    @unsafe public final class IOURing: @unchecked Sendable {
        /// One finished request.
        public struct Completion: Sendable, Equatable {
            public let userData: UInt64
            /// The request's result, or `-errno`.
            public let result: Int32
            public let flags: UInt32
            public init(userData: UInt64, result: Int32, flags: UInt32) {
                self.userData = userData
                self.result = result
                self.flags = flags
            }
        }

        private let ringPointer: UnsafeMutablePointer<aemi_uring>
        private let lock = Mutex<Void>(())

        /// Whether this kernel lets the process create a ring (probed once with a tiny ring).
        public static let isAvailable: Bool = {
            let probe = UnsafeMutablePointer<aemi_uring>.allocate(capacity: 1)
            defer { unsafe probe.deallocate() }
            let status = unsafe aemi_uring_open(probe, 4)
            if status == 0 { unsafe aemi_uring_close(probe) }
            return status == 0
        }()

        /// Creates a ring with room for `entries` in-flight submissions.
        public init(entries: Int) throws(IOURingError) {
            unsafe ringPointer = UnsafeMutablePointer<aemi_uring>.allocate(capacity: 1)
            let status = unsafe aemi_uring_open(ringPointer, UInt32(clamping: max(entries, 2)))
            guard status == 0 else {
                unsafe ringPointer.deallocate()
                throw IOURingError.unavailable(errno: -status)
            }
        }

        deinit {
            unsafe aemi_uring_close(ringPointer)
            unsafe ringPointer.deallocate()
        }

        // MARK: Submission (any thread)

        /// Publishes a one-shot poll of `fd` for the `poll(2)` mask `events`. Returns whether it was queued; submit with ``submitNow()`` or
        /// let the loop's next ``wait(block:)`` carry it.
        @discardableResult
        public func pollAdd(fd: Int32, events: UInt32, userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_poll(ringPointer, fd, events, userData)
                if status == -EBUSY {  // queue full: hand what is queued to the kernel, then retry once
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_poll(ringPointer, fd, events, userData)
                }
                return status == 0
            }
        }

        /// Publishes a cancel of the request submitted with `target` as its user data.
        @discardableResult
        public func cancel(target: UInt64, userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_cancel(ringPointer, target, userData)
                if status == -EBUSY {
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_cancel(ringPointer, target, userData)
                }
                return status == 0
            }
        }

        /// Publishes a no-op that completes at once (carries `userData` back).
        @discardableResult
        public func nop(userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_nop(ringPointer, userData)
                if status == -EBUSY {
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_nop(ringPointer, userData)
                }
                return status == 0
            }
        }

        /// Hands every published entry to the kernel now (a system call), for a submission made off the loop thread.
        public func submitNow() {
            unsafe lock.withLock { _ in unsafe flushLocked() }
        }

        /// Submits what is pending without waiting; the lock is held, which is fine: the call does not block.
        private func flushLocked() {
            let count = unsafe aemi_uring_take_pending(ringPointer)
            guard count > 0 else { return }
            let consumed = unsafe aemi_uring_enter(ringPointer, count, 0)
            unsafe restore(count, consumed: consumed)
        }

        /// Puts back what the kernel did not take (an error, or a partial submit), so no published entry is ever forgotten.
        private func restore(_ submitted: UInt32, consumed: Int32) {
            let taken = consumed < 0 ? 0 : UInt32(consumed)
            if taken < submitted { unsafe ringPointer.pointee.pending += submitted - taken }
        }

        // MARK: Completion (loop thread)

        /// Submits what is pending and, when `block`, waits for at least one completion. Returns `false` on an unexpected error.
        /// The wait itself runs without the lock, so other threads can keep publishing while the loop is parked.
        @discardableResult
        public func wait(block: Bool) -> Bool {
            let count = unsafe lock.withLock { _ in unsafe aemi_uring_take_pending(ringPointer) }
            if count == 0, !block { return true }
            let consumed = unsafe aemi_uring_enter(ringPointer, count, block ? 1 : 0)
            if consumed < 0 || UInt32(consumed) < count {
                unsafe lock.withLock { _ in unsafe restore(count, consumed: consumed) }
            }
            return consumed >= 0 || consumed == -EINTR || consumed == -EBUSY || consumed == -EAGAIN
        }

        /// Calls `body` for every completion that is ready, then releases them to the kernel. Loop thread only.
        ///
        /// When the queue was full the kernel keeps the surplus until it is asked to move it in; this asks, so a caller that reaps and
        /// then parks in ``wait(block:)`` can never leave completions stranded behind a full queue.
        @discardableResult
        public func drainCompletions(_ body: (Completion) -> Void) -> Int {
            var total = 0
            while true {
                let ready = unsafe aemi_uring_cq_ready(ringPointer)
                if ready == 0 {
                    unsafe aemi_uring_flush_overflow(ringPointer)  // moves held surplus in; a no-op when there is none
                    guard unsafe aemi_uring_cq_ready(ringPointer) > 0 else { return total }
                    continue
                }
                for index in 0 ..< ready {
                    let entry = unsafe aemi_uring_cqe_at(ringPointer, index)
                    body(Completion(userData: entry.user_data, result: entry.res, flags: entry.flags))
                }
                unsafe aemi_uring_cq_advance(ringPointer, ready)
                total += Int(ready)
            }
        }
    }
#endif
