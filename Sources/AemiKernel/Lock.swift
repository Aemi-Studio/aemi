// Not in Embedded Swift (ADR 0024): `Synchronization.Mutex` is not there. AemiKernel otherwise builds as Embedded Swift, needing libc only
// (Scripts/check-embedded.sh).
#if !hasFeature(Embedded)
    public import Synchronization

    #if os(Linux)
        private import CAemiCPU
    #endif

    #if os(Linux)
        /// Cold out-of-line Linux ThreadSanitizer mutex hooks.
        ///
        /// Keeps `CAemiCPU` private to `AemiKernel` while allowing `Lock` to stay `@inlinable` with exact
        /// `Synchronization.Mutex` memory layout (zero extra bytes, zero heap allocations, zero ARC).
        @usableFromInline
        internal enum LockTSan {
            @usableFromInline
            internal static let isEnabled: Bool = aemi_tsan_is_enabled() != 0

            @inline(never)
            @usableFromInline
            internal static func preLock(_ address: UInt) {
                aemi_tsan_mutex_pre_lock(address)
            }

            @inline(never)
            @usableFromInline
            internal static func postLock(_ address: UInt) {
                aemi_tsan_mutex_post_lock(address)
            }

            @inline(never)
            @usableFromInline
            internal static func preTryLock(_ address: UInt) {
                aemi_tsan_mutex_pre_try_lock(address)
            }

            @inline(never)
            @usableFromInline
            internal static func postTryLock(_ address: UInt, acquired: Bool) {
                aemi_tsan_mutex_post_try_lock(address, acquired ? 1 : 0)
            }

            @inline(never)
            @usableFromInline
            internal static func preUnlock(_ address: UInt) {
                aemi_tsan_mutex_pre_unlock(address)
            }

            @inline(never)
            @usableFromInline
            internal static func postUnlock(_ address: UInt) {
                aemi_tsan_mutex_post_unlock(address)
            }
        }
    #endif

    /// A non-copyable mutual-exclusion lock guarding `Value`.
    ///
    /// `Lock` wraps `Synchronization.Mutex<Value>` with exact memory layout (`MemoryLayout<Lock<Value>>` matches
    /// `MemoryLayout<Mutex<Value>>`, zero extra bytes, zero heap allocations) and adds Linux ThreadSanitizer
    /// mutex annotations (`pre_lock`, `post_lock`, `pre_unlock`, `post_unlock`) when built with
    /// `--sanitize=thread`.
    ///
    /// On Darwin platforms `Synchronization.Mutex` uses `os_unfair_lock`, which Apple's TSan intercepts natively,
    /// so `Lock` compiles straight to `Mutex` with zero overhead. On Linux, `libswiftSynchronization.so` is
    /// uninstrumented and blocks via raw `futex(2)` syscalls; `Lock` restores full happens-before tracking and
    /// lock-order deadlock checks under Linux TSan while keeping normal builds as light and fast as `Mutex`.
    ///
    /// When you need to store a lock inside a copyable `struct`, an `Array`, or capture it across `Task` /
    /// `@Sendable` closures, use ``Locked`` instead.
    public struct Lock<Value: ~Copyable>: ~Copyable, Sendable {
        @usableFromInline internal let mutex: Mutex<Value>

        /// Creates a lock guarding `initialValue`.
        @inlinable
        public init(_ initialValue: consuming sending Value) {
            self.mutex = Mutex(initialValue)
        }

        /// Creates a lock guarding no state (`Void`).
        @inlinable
        public init() where Value == Void {
            self.mutex = Mutex(())
        }

        /// Acquires the lock, runs `body` with exclusive mutable access to the guarded value, and releases the lock.
        @inlinable
        public borrowing func withLock<Result: ~Copyable, E: Error>(
            _ body: (inout sending Value) throws(E) -> sending Result
        ) throws(E) -> sending Result {
            #if os(Linux)
                if LockTSan.isEnabled {
                    return try withLockTSan(body)
                }
            #endif
            return try mutex.withLock(body)
        }

        /// Attempts to acquire the lock without blocking; runs `body` and returns its result if acquired, or `nil`
        /// if the lock is currently held by another thread.
        @inlinable
        public borrowing func withLockIfAvailable<Result: ~Copyable, E: Error>(
            _ body: (inout sending Value) throws(E) -> sending Result
        ) throws(E) -> sending Result? {
            #if os(Linux)
                if LockTSan.isEnabled {
                    return try withLockIfAvailableTSan(body)
                }
            #endif
            return try mutex.withLockIfAvailable(body)
        }

        #if os(Linux)
            @inline(never)
            @usableFromInline
            internal borrowing func withLockTSan<Result: ~Copyable, E: Error>(
                _ body: (inout sending Value) throws(E) -> sending Result
            ) throws(E) -> sending Result {
                let address = withUnsafePointer(to: mutex) { UInt(bitPattern: $0) }
                LockTSan.preLock(address)
                defer { LockTSan.postUnlock(address) }
                return try mutex.withLock { (value) throws(E) -> sending Result in
                    LockTSan.postLock(address)
                    defer { LockTSan.preUnlock(address) }
                    return try body(&value)
                }
            }

            @inline(never)
            @usableFromInline
            internal borrowing func withLockIfAvailableTSan<Result: ~Copyable, E: Error>(
                _ body: (inout sending Value) throws(E) -> sending Result
            ) throws(E) -> sending Result? {
                let address = withUnsafePointer(to: mutex) { UInt(bitPattern: $0) }
                var acquired = false
                LockTSan.preTryLock(address)
                defer {
                    if acquired {
                        LockTSan.postUnlock(address)
                    } else {
                        LockTSan.postTryLock(address, acquired: false)
                    }
                }
                return try mutex.withLockIfAvailable { (value) throws(E) -> sending Result in
                    acquired = true
                    LockTSan.postTryLock(address, acquired: true)
                    defer { LockTSan.preUnlock(address) }
                    return try body(&value)
                }
            }
        #endif
    }

    /// A copyable, `Sendable` reference wrapper around ``Lock``.
    ///
    /// Use `Locked` when a non-copyable ``Lock`` (or a non-copyable guarded `Value`) needs to live inside a
    /// copyable `struct`, an `Array`, or be captured by value across `Task` and `@Sendable` closures.
    /// Prefer ``Lock`` directly inside `final class` and `actor` storage to avoid the extra heap allocation.
    public final class Locked<Value: ~Copyable>: Sendable {
        @usableFromInline internal let lock: Lock<Value>

        /// Creates a reference-boxed lock guarding `initialValue`.
        @inlinable
        public init(_ initialValue: consuming sending Value) {
            self.lock = Lock(initialValue)
        }

        /// Creates a reference-boxed lock guarding no state (`Void`).
        @inlinable
        public convenience init() where Value == Void {
            self.init(())
        }

        /// Acquires the lock, runs `body` with exclusive mutable access to the guarded value, and releases the lock.
        @inlinable
        public func withLock<Result: ~Copyable, E: Error>(
            _ body: (inout sending Value) throws(E) -> sending Result
        ) throws(E) -> sending Result {
            try lock.withLock(body)
        }

        /// Attempts to acquire the lock without blocking; runs `body` and returns its result if acquired, or `nil`
        /// if the lock is currently held by another thread.
        @inlinable
        public func withLockIfAvailable<Result: ~Copyable, E: Error>(
            _ body: (inout sending Value) throws(E) -> sending Result
        ) throws(E) -> sending Result? {
            try lock.withLockIfAvailable(body)
        }
    }
#endif
