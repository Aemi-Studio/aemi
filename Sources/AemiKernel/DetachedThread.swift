#if !hasFeature(Embedded)
    #if canImport(Darwin)
        private import Darwin
    #elseif canImport(Glibc)
        private import Glibc
    #elseif canImport(Musl)
        private import Musl
    #endif

    /// Spawns detached POSIX threads (`PTHREAD_CREATE_DETACHED`) without Foundation, with an optional page-aligned stack
    /// size (from small 64 KiB watcher threads up to large recursive-visitor stacks).
    public enum DetachedThread {
        /// Starts `work` on a new detached POSIX thread.
        /// - Parameters:
        ///   - stackBytes: Optional minimum stack size in bytes, clamped up to the platform's `PTHREAD_STACK_MIN` and
        ///     rounded to a page multiple. `nil` uses the platform default.
        ///   - work: Closure to run on the new thread.
        /// - Returns: `true` if the thread was created, or `false` if the OS refused it (in which case `work` never runs).
        @discardableResult
        public static func start(
            stackBytes: Int? = nil,
            _ work: @escaping @Sendable () -> Void
        ) -> Bool {
            var attributes = pthread_attr_t()
            guard unsafe pthread_attr_init(&attributes) == 0 else { return false }
            defer { unsafe pthread_attr_destroy(&attributes) }
            if let stackBytes {
                let page = Int(getpagesize())
                let osMin: Int
                #if canImport(Darwin)
                    osMin = Int(PTHREAD_STACK_MIN)
                #else
                    let probed = sysconf(Int32(_SC_THREAD_STACK_MIN))
                    osMin = probed > 0 ? Int(probed) : 131_072
                #endif
                let clamped = max(stackBytes, max(osMin, page))
                let size = (clamped + page - 1) / page * page
                guard unsafe pthread_attr_setstacksize(&attributes, size) == 0 else { return false }
            }
            guard unsafe pthread_attr_setdetachstate(&attributes, Int32(PTHREAD_CREATE_DETACHED)) == 0 else {
                return false
            }
            let context = unsafe Unmanaged.passRetained(Job(work)).toOpaque()
            #if canImport(Darwin)
                var thread: pthread_t?
                let status = unsafe pthread_create(
                    &thread,
                    &attributes,
                    { unsafe DetachedThread.trampoline($0) },
                    context
                )
            #else
                // `pthread_create` takes a `pthread_t` slot to write, whose Swift type differs by libc (an integer on glibc, an
                // optional pointer on musl). The thread is detached and its id never read, so any scratch slot will do.
                let status = unsafe Self.withThreadSlot { slot in
                    unsafe pthread_create(
                        slot,
                        &attributes,
                        { context in
                            guard let context = unsafe context else { return nil }
                            return unsafe DetachedThread.trampoline(context)
                        },
                        context
                    )
                }
            #endif
            if status != 0 {
                unsafe Unmanaged<Job>.fromOpaque(context).release()
                return false
            }
            return true
        }

        /// Runs `body` with scratch memory for one value of whatever type `body` needs (inferred from its use).
        private static func withThreadSlot<Handle>(_ body: (UnsafeMutablePointer<Handle>) -> Int32) -> Int32 {
            withUnsafeTemporaryAllocation(of: Handle.self, capacity: 1) { buffer in
                guard let slot = buffer.baseAddress else { return EINVAL }
                return unsafe body(slot)
            }
        }

        private final class Job: Sendable {
            let work: @Sendable () -> Void
            init(_ work: @escaping @Sendable () -> Void) { self.work = work }
        }

        private static func trampoline(_ context: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
            unsafe Unmanaged<Job>.fromOpaque(context).takeRetainedValue().work()
            return nil
        }
    }
#endif
