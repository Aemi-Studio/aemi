#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// How much slower than usual this process runs: under the thread or address sanitizer, many times.
///
/// The real-time waits of this kit (``waitUntil(timeout:every:label:isolation:sourceLocation:_:)``,
/// ``withDeadline(within:_:)``, ``AsyncEventProbe``'s and ``waitForObservedState(timeout:label:sourceLocation:_:)``) are hang
/// guards, not latency assertions: their deadlines are multiplied by ``factor``, so a wait that passes in a plain run passes
/// under a sanitizer too. A wait on a ``TestClock`` is the test's to drive and is not scaled. A test's own time limit can use it:
///
/// ```swift
/// @Test(.timeLimit(.minutes(1 * SanitizerScale.factor)))
/// ```
public enum SanitizerScale {
    /// A sanitizer this process runs under.
    public enum Sanitizer: Sendable, Equatable {
        case thread, address
    }

    /// The sanitizer this process runs under, from the runtime's symbols: nil in a plain run.
    public static let running: Sanitizer? = {
        if hasSymbol("__tsan_init") { return .thread }
        if hasSymbol("__asan_init") { return .address }
        return nil
    }()

    /// What real-time deadlines are multiplied by in this process.
    public static let factor = factor(for: running)

    /// What real-time deadlines are multiplied by under `sanitizer`: the thread sanitizer slows a run by up to about ten times, the
    /// address sanitizer by a few, and a plain run not at all.
    public static func factor(for sanitizer: Sanitizer?) -> Int {
        switch sanitizer {
            case .thread?: 10
            case .address?: 5
            case nil: 1
        }
    }

    /// `duration`, as long as it takes in this process.
    public static func scaled(_ duration: Duration) -> Duration { duration * factor }

    /// Whether the process defines `name`: the sanitizer runtimes export their initializers, and dlsym through the process's own
    /// global scope finds them when, and only when, this run is instrumented. (The handle is bound, not passed optional: Glibc
    /// declares dlsym and dlclose with a non-optional handle.)
    private static func hasSymbol(_ name: String) -> Bool {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return false }
        defer { dlclose(handle) }
        return dlsym(handle, name) != nil
    }
}
