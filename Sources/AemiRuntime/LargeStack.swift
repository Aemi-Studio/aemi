#if canImport(Darwin)
    private import Darwin
#elseif canImport(Glibc)
    private import Glibc
#elseif canImport(Musl)
    private import Musl
#endif

/// Spawns detached POSIX threads, optionally with an enlarged stack.
///
/// Deeply recursive algorithms (syntax visitors, location converters, deep directory walks) can overflow the
/// cooperative thread pool's small default stacks (512 KiB on Darwin). A detached POSIX thread with an explicit
/// stack size reserves virtual address space and only commits pages actually touched, while `run` bridges the
/// result back to `async` through a continuation so no cooperative worker blocks.
public enum LargeStack {
    /// Default stack size (256 MiB, reserved lazily on demand).
    public static let defaultSize = 256 << 20

    /// Runs `body` on a fresh detached thread whose stack is at least `stackSize` bytes, returning its result.
    /// If the OS refuses to spawn a thread, `body` executes inline on the caller's thread.
    public static func run<R: Sendable>(
        stackSize: Int = defaultSize,
        _ body: @escaping @Sendable () -> R
    ) async -> R {
        await withCheckedContinuation { (continuation: CheckedContinuation<R, Never>) in
            let job = Job { continuation.resume(returning: body()) }
            if !spawn(job, stackSize: stackSize) { job.work() }
        }
    }

    /// Spawns `work` on a detached POSIX thread, optionally requesting a minimum stack size in bytes.
    /// Returns `false` if thread creation fails (caller may fall back to running `work` inline).
    public static func spawn(
        stackSize: Int? = nil,
        _ work: @escaping @Sendable () -> Void
    ) -> Bool {
        spawn(Job(work), stackSize: stackSize)
    }

    /// Kept alive across the C `pthread_create` boundary via an unbalanced retain.
    private final class Job: Sendable {
        let work: @Sendable () -> Void
        init(_ work: @escaping @Sendable () -> Void) { self.work = work }
    }

    private static func spawn(_ job: Job, stackSize: Int?) -> Bool {
        var attributes = pthread_attr_t()
        guard unsafe pthread_attr_init(&attributes) == 0 else { return false }
        defer { unsafe pthread_attr_destroy(&attributes) }
        if let stackSize {
            let page = Int(getpagesize())
            let size = (max(stackSize, page) + page - 1) / page * page
            guard unsafe pthread_attr_setstacksize(&attributes, size) == 0 else { return false }
        }
        guard unsafe pthread_attr_setdetachstate(&attributes, Int32(PTHREAD_CREATE_DETACHED)) == 0 else {
            return false
        }
        let context = unsafe Unmanaged.passRetained(job).toOpaque()
        #if canImport(Darwin)
            var thread: pthread_t?
            let status = unsafe pthread_create(&thread, &attributes, { unsafe LargeStack.start($0) }, context)
        #else
            var thread = pthread_t()
            let status = unsafe pthread_create(
                &thread,
                &attributes,
                { context in
                    guard let context = unsafe context else { return nil }
                    return unsafe LargeStack.start(context)
                },
                context
            )
        #endif
        if status != 0 {
            unsafe Unmanaged<Job>.fromOpaque(context).release()
            return false
        }
        return true
    }

    private static func start(_ context: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
        unsafe Unmanaged<Job>.fromOpaque(context).takeRetainedValue().work()
        return nil
    }
}
