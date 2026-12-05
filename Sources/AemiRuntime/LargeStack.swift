internal import AemiKernel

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
            let started = DetachedThread.start(stackBytes: stackSize) {
                continuation.resume(returning: body())
            }
            if !started { continuation.resume(returning: body()) }
        }
    }

    /// Spawns `work` on a detached POSIX thread, optionally requesting a minimum stack size in bytes.
    /// Returns `false` if thread creation fails (caller may fall back to running `work` inline).
    public static func spawn(
        stackSize: Int? = nil,
        _ work: @escaping @Sendable () -> Void
    ) -> Bool {
        DetachedThread.start(stackBytes: stackSize, work)
    }
}
