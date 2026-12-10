#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// A type holding sensitive memory that can be explicitly scrubbed in place via compiler-proof
/// zeroization (`AemiKernels.secureZero`).
public protocol Zeroizable: ~Copyable {
    /// Overwrites all sensitive state with zeros in a manner immune to dead-store elimination.
    mutating func zeroize()
}

/// A type whose values can be compared for equality in constant time (resistant to timing
/// side-channels, CWE-208).
public protocol ConstantTimeEquatable: ~Copyable {
    /// Returns `true` iff `self` and `other` hold identical bytes, using a compiler-barriered
    /// constant-time comparison over equal-length values.
    func constantTimeEquals(_ other: borrowing Self) -> Bool
}

/// Non-copyable (`~Copyable`), CoW-immune heap buffer for cryptographic keys and secrets.
///
/// Allocates raw storage directly (never backed by Swift `Array`, so Copy-on-Write cannot silently
/// copy secrets or cause `deinit` to wipe a clone while leaving the original allocation intact),
/// locks pages in RAM via `mlock` when permitted, and unconditionally scrubs memory with
/// `AemiKernels.secureZero` before `munlock` + `deallocate`.
@safe
public struct SecretBuffer: ~Copyable, @unchecked Sendable, Zeroizable, ConstantTimeEquatable {
    private let base: UnsafeMutablePointer<UInt8>?
    /// Number of secret bytes held.
    public let count: Int

    /// Whether the buffer holds zero bytes.
    public var isEmpty: Bool { count == 0 }

    /// Redacted textual description (never exposes secret bytes).
    public var description: String { "<SecretBuffer redacted (\(count) bytes)>" }

    /// Redacted debug description (never exposes secret bytes).
    public var debugDescription: String { description }

    /// Allocates `count` zero-initialized bytes and pins them in RAM when `mlock` is permitted.
    public init(count: Int) {
        precondition(count >= 0, "SecretBuffer count must be non-negative")
        self.count = count
        guard count > 0 else {
            unsafe self.base = nil
            return
        }
        let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        unsafe ptr.initialize(repeating: 0, count: count)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            _ = unsafe mlock(ptr, count)
        #endif
        unsafe self.base = ptr
    }

    /// Copies `bytes` into a locked, CoW-immune secret buffer.
    public init(copying bytes: [UInt8]) {
        self.init(count: bytes.count)
        if let base = unsafe self.base, !bytes.isEmpty {
            bytes.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                unsafe base.update(from: srcBase, count: bytes.count)
            }
        }
    }

    /// Copies `bytes` from an unsafe buffer pointer into a locked, CoW-immune secret buffer.
    @unsafe
    public init(copying buffer: UnsafeBufferPointer<UInt8>) {
        self.init(count: buffer.count)
        if let base = unsafe self.base, let srcBase = buffer.baseAddress,
            !buffer.isEmpty
        {
            unsafe base.update(from: srcBase, count: buffer.count)
        }
    }

    /// Copies `bytes` into a locked secret buffer and immediately scrubs & empties the caller's
    /// `inout` array in place via `AemiKernels.secureZero` (zero CoW aliasing).
    public init(taking bytes: inout [UInt8]) {
        self.init(copying: bytes)
        AemiKernels.secureZero(&bytes)
        bytes.removeAll(keepingCapacity: false)
    }

    deinit {
        guard let base = unsafe self.base, count > 0 else { return }
        unsafe AemiKernels.secureZero(base, count: count)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            _ = unsafe munlock(base, count)
        #endif
        unsafe base.deallocate()
    }

    /// Read-only access to the secret bytes without copying them out.
    @unsafe
    public func withUnsafeBytes<R, E: Error>(
        _ body: (UnsafeBufferPointer<UInt8>) throws(E) -> R
    ) throws(E) -> R {
        try unsafe body(UnsafeBufferPointer(start: base, count: count))
    }

    /// Mutable access to fill or transform the secret bytes in place.
    @unsafe
    public mutating func withUnsafeMutableBytes<R, E: Error>(
        _ body: (UnsafeMutableBufferPointer<UInt8>) throws(E) -> R
    ) throws(E) -> R {
        try unsafe body(UnsafeMutableBufferPointer(start: base, count: count))
    }

    /// Borrows the secret bytes as a bounds-checked, non-escaping `Span<UInt8>`.
    public func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        let buffer = unsafe UnsafeBufferPointer(start: base, count: count)
        let span = unsafe Span(_unsafeElements: buffer)
        return try body(span)
    }

    /// Constant-time comparison against another `SecretBuffer`.
    public func constantTimeEquals(_ other: borrowing SecretBuffer) -> Bool {
        guard count == other.count else { return false }
        guard let a = unsafe self.base, let b = unsafe other.base, count > 0 else { return true }
        return unsafe AemiKernels.constantTimeEqual(a, b, count: count)
    }

    /// Explicitly zeros all bytes immediately (also performed unconditionally in `deinit`).
    public mutating func zeroize() {
        guard let base = unsafe self.base, count > 0 else { return }
        unsafe AemiKernels.secureZero(base, count: count)
    }
}

/// Immutable, reference-counted wrapper around ``SecretBuffer`` for copyable `Sendable` key types
/// (such as decapsulation keys, AEAD schedules, and traffic IVs).
///
/// Avoids Swift `Array` Copy-on-Write altogether, pins storage via `mlock`, wipes on last release,
/// compares in constant time, and redacts itself from `String(describing:)`.
@safe
public final class SecretBox: @unchecked Sendable, ConstantTimeEquatable,
    CustomStringConvertible, CustomDebugStringConvertible
{
    private let buffer: SecretBuffer

    /// Number of secret bytes held.
    public var count: Int { buffer.count }

    /// Whether the box is empty.
    public var isEmpty: Bool { buffer.isEmpty }

    /// Redacted textual description (never exposes secret bytes).
    public var description: String { "<SecretBox redacted (\(count) bytes)>" }

    /// Redacted debug description (never exposes secret bytes).
    public var debugDescription: String { description }

    /// Copies `bytes` into an immutable, locked, zeroizing box.
    public init(copying bytes: [UInt8]) {
        self.buffer = SecretBuffer(copying: bytes)
    }

    /// Copies `buffer` into an immutable, locked, zeroizing box.
    @unsafe
    public init(copying buffer: UnsafeBufferPointer<UInt8>) {
        self.buffer = unsafe SecretBuffer(copying: buffer)
    }

    /// Takes ownership of `bytes` into an immutable locked box, scrubbing and emptying `bytes`.
    public init(taking bytes: inout [UInt8]) {
        self.buffer = SecretBuffer(taking: &bytes)
    }

    /// Consumes a ``SecretBuffer`` into a shared immutable box without copying its bytes.
    public init(consuming buffer: consuming SecretBuffer) {
        self.buffer = buffer
    }

    /// Read-only access to the secret bytes without copying them out.
    @unsafe
    public func withUnsafeBytes<R, E: Error>(
        _ body: (UnsafeBufferPointer<UInt8>) throws(E) -> R
    ) throws(E) -> R {
        try unsafe buffer.withUnsafeBytes(body)
    }

    /// Borrows the secret bytes as a bounds-checked, non-escaping `Span<UInt8>`.
    public func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        try buffer.withSpan(body)
    }

    /// Constant-time comparison against another `SecretBox`.
    public func constantTimeEquals(_ other: borrowing SecretBox) -> Bool {
        buffer.constantTimeEquals(other.buffer)
    }
}
