#if canImport(Glibc) || canImport(Musl)
    internal import CAemiIOURing
    internal import Synchronization

    #if canImport(Glibc)
        internal import Glibc
    #else
        internal import Musl
    #endif

    /// Why a ring or provided buffer ring could not be created.
    public enum IOURingError: Error, Equatable, Sendable {
        /// The kernel has no io_uring, forbids it (`ENOSYS`, `EPERM`), or rejected the setup/registration.
        case unavailable(errno: Int32)
    }

    /// Setup options for ``IOURing/init(entries:options:)`` (SOTA study S-27).
    public struct IOURingOptions: OptionSet, Sendable, Equatable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Kernel-enforced single-issuer ring (`IORING_SETUP_SINGLE_ISSUER`, Linux 6.0+).
        public static let singleIssuer = Self(rawValue: UInt32(AEMI_URING_OPT_SINGLE_ISSUER))
        /// Defers kernel `task_work` until `io_uring_enter` (`IORING_SETUP_DEFER_TASKRUN`, Linux 6.1+, implies `singleIssuer`).
        public static let deferTaskrun = Self(rawValue: UInt32(AEMI_URING_OPT_DEFER_TASKRUN))
        /// Hardens the ring via `IORING_REGISTER_RESTRICTIONS` allow-listing only the opcodes used by `AemiIOURing`.
        public static let restrictOpcodes = Self(rawValue: UInt32(AEMI_URING_OPT_RESTRICT_OPS))
        /// Recommended production server profile: single-issuer + deferred taskrun + opcode allow-list.
        public static let hardenedLoop: Self = [.singleIssuer, .deferTaskrun, .restrictOpcodes]
    }

    /// Runtime `io_uring` observability snapshot (`uringscope`-inspired health counters).
    public struct IOURingTelemetry: Sendable, Equatable {
        public let enterCalls: UInt64
        public let submitted: UInt64
        public let completed: UInt64
        public let sqFullFlushes: UInt64
        public let cqOverflowFlushes: UInt64
        public let enobufsEvents: UInt64
    }

    /// A ring-owned provided buffer ring (`IORING_REGISTER_PBUF_RING`) guaranteeing cancellation-safe DMA ownership:
    /// every buffer ID starts kernel-owned, transfers to user space ONLY upon matching CQE delivery, and is
    /// recycled explicitly (with double-recycle rejection).
    @safe public final class IOURingProvidedBufferRing: @unchecked Sendable {
        private let ringPointer: UnsafeMutablePointer<aemi_uring>
        private let pbufPointer: UnsafeMutablePointer<aemi_uring_pbuf_ring>
        public let groupID: UInt16
        public let entryCount: Int
        public let bufferSize: Int

        internal init(
            ringPointer: UnsafeMutablePointer<aemi_uring>,
            entries: Int,
            bufferSize: Int,
            groupID: UInt16
        ) throws(IOURingError) {
            unsafe self.ringPointer = ringPointer
            unsafe self.pbufPointer = UnsafeMutablePointer<aemi_uring_pbuf_ring>.allocate(capacity: 1)
            self.groupID = groupID
            self.entryCount = entries
            self.bufferSize = bufferSize
            let status = unsafe aemi_uring_pbuf_register(
                ringPointer,
                pbufPointer,
                UInt32(clamping: entries),
                UInt32(clamping: bufferSize),
                groupID
            )
            guard status == 0 else {
                unsafe pbufPointer.deallocate()
                throw IOURingError.unavailable(errno: -status)
            }
        }

        deinit {
            unsafe aemi_uring_pbuf_unregister(ringPointer, pbufPointer)
            unsafe pbufPointer.deallocate()
        }

        /// Borrows the received payload bytes for `bufferID` (`length` bytes from CQE `result`) and automatically
        /// recycles `bufferID` back to the kernel ring when `body` returns — eliminating leaks and double-recycles.
        @discardableResult
        public func withReceivedBytes<R>(
            bufferID: UInt16,
            length: Int,
            _ body: (UnsafeBufferPointer<UInt8>) throws -> R
        ) rethrows -> R? {
            guard length >= 0, length <= bufferSize else { return nil }
            guard unsafe aemi_uring_pbuf_take_from_cqe(pbufPointer, bufferID) == 0 else { return nil }
            defer { _ = unsafe aemi_uring_pbuf_recycle(pbufPointer, bufferID) }
            guard let base = unsafe aemi_uring_pbuf_data(pbufPointer, bufferID) else { return nil }
            return try unsafe body(UnsafeBufferPointer(start: base, count: length))
        }
    }

    /// A Linux `io_uring` supporting both readiness (`POLL_ADD`, `ASYNC_CANCEL`, `NOP`) and cancellation-safe
    /// completion I/O (`ACCEPT` multishot, `RECV` multishot with `IOURingProvidedBufferRing`, `SEND`,
    /// `SINGLE_ISSUER | DEFER_TASKRUN`, `IORING_REGISTER_RESTRICTIONS`, and health telemetry).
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

            /// Whether the kernel will emit additional CQEs for this multishot request (`IORING_CQE_F_MORE`).
            public var hasMore: Bool { (flags & UInt32(AEMI_IORING_CQE_F_MORE)) != 0 }

            /// The provided-buffer ID selected by the kernel when `IORING_CQE_F_BUFFER` is set.
            public var bufferID: UInt16? {
                guard (flags & UInt32(AEMI_IORING_CQE_F_BUFFER)) != 0 else { return nil }
                return UInt16(truncatingIfNeeded: flags >> UInt32(AEMI_IORING_CQE_BUFFER_SHIFT))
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

        /// Creates a ring with room for `entries` in-flight submissions and optional `IOURingOptions`.
        public init(entries: Int, options: IOURingOptions = []) throws(IOURingError) {
            unsafe ringPointer = UnsafeMutablePointer<aemi_uring>.allocate(capacity: 1)
            let status = unsafe aemi_uring_open_with_options(
                ringPointer,
                UInt32(clamping: max(entries, 2)),
                options.rawValue
            )
            guard status == 0 else {
                unsafe ringPointer.deallocate()
                throw IOURingError.unavailable(errno: -status)
            }
        }

        deinit {
            unsafe aemi_uring_close(ringPointer)
            unsafe ringPointer.deallocate()
        }

        /// Registers a ring-owned provided buffer ring for cancellation-safe multishot `RECV`.
        public func registerProvidedBufferRing(
            entries: Int,
            bufferSize: Int,
            groupID: UInt16 = 0
        ) throws(IOURingError) -> IOURingProvidedBufferRing {
            try unsafe IOURingProvidedBufferRing(
                ringPointer: ringPointer,
                entries: entries,
                bufferSize: bufferSize,
                groupID: groupID
            )
        }

        /// Current runtime telemetry counters (`enterCalls`, `submitted`, `completed`, overflows, `-ENOBUFS`).
        public var telemetry: IOURingTelemetry {
            unsafe lock.withLock { _ in
                let s = unsafe ringPointer.pointee.stats
                return IOURingTelemetry(
                    enterCalls: s.enter_calls,
                    submitted: s.submitted,
                    completed: s.completed,
                    sqFullFlushes: s.sq_full_flushes,
                    cqOverflowFlushes: s.cq_overflow_flushes,
                    enobufsEvents: s.enobufs_events
                )
            }
        }

        // MARK: Submission (any thread)

        @discardableResult
        public func pollAdd(fd: Int32, events: UInt32, userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_poll(ringPointer, fd, events, userData)
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_poll(ringPointer, fd, events, userData)
                }
                return status == 0
            }
        }

        @discardableResult
        public func cancel(target: UInt64, userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_cancel(ringPointer, target, userData)
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_cancel(ringPointer, target, userData)
                }
                return status == 0
            }
        }

        @discardableResult
        public func nop(userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_nop(ringPointer, userData)
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_nop(ringPointer, userData)
                }
                return status == 0
            }
        }

        /// Queues an `IORING_OP_ACCEPT` (multishot by default) on `listenFD`.
        @discardableResult
        public func accept(listenFD: Int32, multishot: Bool = true, userData: UInt64) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_accept(
                    ringPointer,
                    listenFD,
                    multishot ? 1 : 0,
                    userData
                )
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_accept(
                        ringPointer,
                        listenFD,
                        multishot ? 1 : 0,
                        userData
                    )
                }
                return status == 0
            }
        }

        /// Queues an `IORING_OP_RECV` selecting buffers from provided buffer ring `groupID`.
        @discardableResult
        public func recvProvided(
            fd: Int32,
            groupID: UInt16 = 0,
            multishot: Bool = true,
            userData: UInt64
        ) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_recv_pbuf(
                    ringPointer,
                    fd,
                    groupID,
                    multishot ? 1 : 0,
                    userData
                )
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_recv_pbuf(
                        ringPointer,
                        fd,
                        groupID,
                        multishot ? 1 : 0,
                        userData
                    )
                }
                return status == 0
            }
        }

        /// Queues an `IORING_OP_SEND` from pinned buffer `base[0..<length)` (`MSG_NOSIGNAL`).
        /// Caller must keep `base` alive until the matching CQE arrives (even on cancellation).
        @discardableResult
        public func send(
            fd: Int32,
            base: UnsafePointer<UInt8>,
            length: Int,
            userData: UInt64
        ) -> Bool {
            unsafe lock.withLock { _ in
                var status = unsafe aemi_uring_prep_send(
                    ringPointer,
                    fd,
                    base,
                    UInt32(clamping: max(length, 0)),
                    userData
                )
                if status == -EBUSY {
                    unsafe ringPointer.pointee.stats.sq_full_flushes += 1
                    unsafe flushLocked()
                    status = unsafe aemi_uring_prep_send(
                        ringPointer,
                        fd,
                        base,
                        UInt32(clamping: max(length, 0)),
                        userData
                    )
                }
                return status == 0
            }
        }

        public func submitNow() {
            unsafe lock.withLock { _ in unsafe flushLocked() }
        }

        private func flushLocked() {
            let count = unsafe aemi_uring_take_pending(ringPointer)
            guard count > 0 else { return }
            let consumed = unsafe aemi_uring_enter(ringPointer, count, 0)
            unsafe restore(count, consumed: consumed)
        }

        private func restore(_ submitted: UInt32, consumed: Int32) {
            let taken = consumed < 0 ? 0 : UInt32(consumed)
            if taken < submitted { unsafe ringPointer.pointee.pending += submitted - taken }
        }

        // MARK: Completion (loop thread)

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

        @discardableResult
        public func drainCompletions(_ body: (Completion) -> Void) -> Int {
            var total = 0
            while true {
                let ready = unsafe aemi_uring_cq_ready(ringPointer)
                if ready == 0 {
                    unsafe aemi_uring_flush_overflow(ringPointer)
                    guard unsafe aemi_uring_cq_ready(ringPointer) > 0 else { return total }
                    continue
                }
                for index in 0 ..< ready {
                    let entry = unsafe aemi_uring_cqe_at(ringPointer, index)
                    if entry.res == -ENOBUFS {
                        unsafe ringPointer.pointee.stats.enobufs_events += 1
                    }
                    body(Completion(userData: entry.user_data, result: entry.res, flags: entry.flags))
                }
                unsafe aemi_uring_cq_advance(ringPointer, ready)
                total += Int(ready)
            }
        }
    }
#endif
