internal import AemiKernels

#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// Heap-allocated byte buffer for cryptographic keys and secrets: locked in RAM (`mlock`, never
/// written to swap when permitted) and wiped via compiler-proof `AemiKernels.secureZero` before
/// deallocation. Non-copyable (`~Copyable`) so secrets cannot be accidentally duplicated.
public struct SecretBuffer: ~Copyable, @unchecked Sendable {
    private let base: UnsafeMutablePointer<UInt8>?
    public let count: Int

    /// Allocates `count` zero-initialized bytes and pins them in RAM when `mlock` is permitted.
    public init(count: Int) {
        precondition(count >= 0, "SecretBuffer count must be non-negative")
        self.count = count
        guard count > 0 else {
            self.base = nil
            return
        }
        let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        ptr.initialize(repeating: 0, count: count)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            _ = mlock(ptr, count)
        #endif
        self.base = ptr
    }

    /// Copies `bytes` into a locked secret buffer.
    public init(copying bytes: [UInt8]) {
        self.init(count: bytes.count)
        if let base, !bytes.isEmpty {
            bytes.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                base.update(from: srcBase, count: bytes.count)
            }
        }
    }

    deinit {
        guard let base, count > 0 else { return }
        AemiKernels.secureZero(base, count: count)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            _ = munlock(base, count)
        #endif
        base.deallocate()
    }

    /// Read-only access to the secret bytes without copying them out.
    public func withUnsafeBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try body(UnsafeBufferPointer(start: base, count: count))
    }

    /// Mutable access to fill or transform the secret bytes in place.
    public mutating func withUnsafeMutableBytes<R>(
        _ body: (UnsafeMutableBufferPointer<UInt8>) throws -> R
    ) rethrows -> R {
        try body(UnsafeMutableBufferPointer(start: base, count: count))
    }

    /// Constant-time comparison against another `SecretBuffer`.
    public func constantTimeEquals(_ other: borrowing SecretBuffer) -> Bool {
        guard count == other.count else { return false }
        guard let a = base, let b = other.base, count > 0 else { return true }
        return AemiKernels.constantTimeEqual(a, b, count: count)
    }

    /// Explicitly zeros all bytes immediately (also performed automatically in `deinit`).
    public mutating func zeroize() {
        guard let base, count > 0 else { return }
        AemiKernels.secureZero(base, count: count)
    }
}
