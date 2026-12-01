/// An exclusively-owned, growable byte buffer (`~Copyable`) for serializers and wire encoders.
///
/// Appending byte-by-byte to a copy-on-write `[UInt8]` pays a uniqueness check
/// (`swift_isUniquelyReferenced_nonNull_native`) on every call when the optimizer cannot prove
/// uniqueness across non-inlined helpers (typically 15–25% of CPU in JSON, Protobuf, TOML, and CSV
/// encoding). Because `ByteSink` is `~Copyable`, its backing storage is statically uniquely owned,
/// so writes check only capacity—zero CoW checks, zero ARC traffic on the hot path—while keeping
/// bounds safety and finishing into a standard `[UInt8]` in one move (`finish()`).
///
/// Embedded-Swift compatible (only libc `memcpy` / `malloc` via `UnsafeMutableBufferPointer`; no
/// Foundation, no runtime locks). Under `.strictMemorySafety()`, every pointer access is contained
/// here behind safe, bounds-checked methods.
@safe
public struct ByteSink: ~Copyable {
    @usableFromInline var buffer: UnsafeMutableBufferPointer<UInt8>
    @usableFromInline var countStorage: Int

    /// Creates an empty sink, optionally pre-allocating `capacity` bytes.
    @inlinable
    public init(capacity: Int = 256) {
        let initial = capacity > 0 ? capacity : 0
        if initial > 0 {
            unsafe buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: initial)
        } else {
            unsafe buffer = UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
        }
        countStorage = 0
    }

    @inlinable
    deinit {
        unsafe buffer.deallocate()
    }

    /// Bytes written so far.
    @inlinable public var count: Int { countStorage }

    /// Current allocated capacity in bytes.
    @inlinable public var capacity: Int { unsafe buffer.count }

    /// Whether zero bytes have been written.
    @inlinable public var isEmpty: Bool { countStorage == 0 }

    /// Ensures room for at least `additional` more bytes without reallocating.
    @inlinable
    @inline(__always)
    public mutating func reserveAdditional(_ additional: Int) {
        let needed = countStorage &+ additional
        if unsafe needed > buffer.count || additional < 0 {
            grow(toAtLeast: countStorage + max(0, additional))
        }
    }

    /// Out-of-line growth: doubles capacity (minimum 64 bytes) or reaches `minimum`.
    @usableFromInline
    mutating func grow(toAtLeast minimum: Int) {
        let current = unsafe buffer.count
        let doubled = current < 64 ? 64 : (current <= Int.max / 2 ? current * 2 : Int.max)
        let nextCap = max(minimum, doubled)
        let next = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: nextCap)
        if countStorage > 0, let src = unsafe buffer.baseAddress, let dst = next.baseAddress {
            unsafe dst.initialize(from: src, count: countStorage)
        }
        unsafe buffer.deallocate()
        unsafe buffer = next
    }

    /// Appends a single byte.
    @inlinable
    @inline(__always)
    public mutating func append(_ byte: UInt8) {
        let c = countStorage
        if unsafe c == buffer.count { grow(toAtLeast: c + 1) }
        unsafe buffer.baseAddress!.advanced(by: c).pointee = byte
        countStorage = c &+ 1
    }

    /// Appends two bytes with a single capacity check.
    @inlinable
    @inline(__always)
    public mutating func append(_ b0: UInt8, _ b1: UInt8) {
        let c = countStorage
        if unsafe c &+ 2 > buffer.count { grow(toAtLeast: c + 2) }
        let p = unsafe buffer.baseAddress!.advanced(by: c)
        unsafe p[0] = b0
        unsafe p[1] = b1
        countStorage = c &+ 2
    }

    /// Appends four bytes with a single capacity check (e.g. `true`, `null`).
    @inlinable
    @inline(__always)
    public mutating func append(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) {
        let c = countStorage
        if unsafe c &+ 4 > buffer.count { grow(toAtLeast: c + 4) }
        let p = unsafe buffer.baseAddress!.advanced(by: c)
        unsafe p[0] = b0
        unsafe p[1] = b1
        unsafe p[2] = b2
        unsafe p[3] = b3
        countStorage = c &+ 4
    }

    /// Appends five bytes with a single capacity check (e.g. `false`).
    @inlinable
    @inline(__always)
    public mutating func append(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) {
        let c = countStorage
        if unsafe c &+ 5 > buffer.count { grow(toAtLeast: c + 5) }
        let p = unsafe buffer.baseAddress!.advanced(by: c)
        unsafe p[0] = b0
        unsafe p[1] = b1
        unsafe p[2] = b2
        unsafe p[3] = b3
        unsafe p[4] = b4
        countStorage = c &+ 5
    }

    /// Appends `count` bytes from `source`.
    /// - Precondition: `source` is valid for `count` readable bytes; `count >= 0`.
    @inlinable
    @inline(__always)
    @unsafe
    public mutating func append(bytes source: UnsafePointer<UInt8>, count length: Int) {
        guard length > 0 else { return }
        let c = countStorage
        if unsafe c &+ length > buffer.count { grow(toAtLeast: c + length) }
        unsafe buffer.baseAddress!.advanced(by: c).initialize(from: source, count: length)
        countStorage = c &+ length
    }

    /// Appends a buffer of bytes.
    @inlinable
    @inline(__always)
    public mutating func append(_ source: UnsafeBufferPointer<UInt8>) {
        guard let base = source.baseAddress, !source.isEmpty else { return }
        unsafe append(bytes: base, count: source.count)
    }

    /// Appends an array of bytes.
    @inlinable
    @inline(__always)
    public mutating func append(_ source: [UInt8]) {
        guard !source.isEmpty else { return }
        source.withUnsafeBufferPointer { buf in
            unsafe append(buf)
        }
    }

    /// Appends the UTF-8 bytes of a `StaticString` without intermediate copies.
    @inlinable
    @inline(__always)
    public mutating func append(_ literal: StaticString) {
        literal.withUTF8Buffer { buf in
            unsafe append(buf)
        }
    }

    /// Appends `count` copies of `byte` (e.g. indentation or zero padding).
    @inlinable
    @inline(__always)
    public mutating func append(repeating byte: UInt8, count length: Int) {
        guard length > 0 else { return }
        let c = countStorage
        if unsafe c &+ length > buffer.count { grow(toAtLeast: c + length) }
        unsafe buffer.baseAddress!.advanced(by: c).initialize(repeating: byte, count: length)
        countStorage = c &+ length
    }

    /// Appends up to `maxCount` bytes written directly into the sink's tail by `body`.
    /// `body` receives a pointer with at least `maxCount` writable bytes and returns how many
    /// bytes it actually wrote (must be in `0 ... maxCount`).
    ///
    /// This lets formatters (integers, floats, varints, hex) write straight into the destination
    /// buffer with a single capacity check and zero intermediate stack copy.
    @inlinable
    @inline(__always)
    @unsafe
    public mutating func appendWriting(
        maxCount: Int,
        _ body: (UnsafeMutablePointer<UInt8>) -> Int
    ) {
        precondition(maxCount >= 0, "ByteSink.appendWriting requires non-negative maxCount")
        let c = countStorage
        if unsafe c &+ maxCount > buffer.count { grow(toAtLeast: c + maxCount) }
        guard let base = unsafe buffer.baseAddress else { return }
        let written = unsafe body(base.advanced(by: c))
        precondition(written >= 0 && written <= maxCount, "ByteSink.appendWriting wrote out of bounds")
        countStorage = c &+ written
    }

    /// Truncates the written length to `newCount` (for rollback on a failed nested write).
    @inlinable
    public mutating func truncate(to newCount: Int) {
        precondition(newCount >= 0 && newCount <= countStorage, "ByteSink.truncate out of range")
        countStorage = newCount
    }

    /// Shifts `bytes[from ..< count]` right by `delta` bytes (used by length-prefixed encoders such
    /// as protobuf `WireWriter` when a nested message length grows past 1 byte).
    @inlinable
    public mutating func shiftTailRight(from start: Int, by delta: Int) {
        precondition(start >= 0 && start <= countStorage && delta >= 0)
        guard delta > 0 else { return }
        let tailLen = countStorage - start
        let needed = countStorage + delta
        if unsafe needed > buffer.count { grow(toAtLeast: needed) }
        if tailLen > 0, let base = unsafe buffer.baseAddress {
            unsafe (base + start + delta).moveInitialize(from: base + start, count: tailLen)
        }
        countStorage = needed
    }

    /// Overwrites `bytes[offset ..< offset + source.count]` with `source`.
    @inlinable
    public mutating func overwrite(at offset: Int, with source: UnsafeBufferPointer<UInt8>) {
        precondition(offset >= 0 && offset + source.count <= countStorage)
        guard let src = source.baseAddress, let dst = unsafe buffer.baseAddress, !source.isEmpty else { return }
        unsafe (dst + offset).update(from: src, count: source.count)
    }

    /// Resets the length to zero while keeping the allocated storage.
    @inlinable
    public mutating func reset() {
        countStorage = 0
    }

    /// Borrows the written bytes for reading without copying.
    @inlinable
    public func withUnsafeBytes<R, E: Error>(_ body: (UnsafeBufferPointer<UInt8>) throws(E) -> R) throws(E) -> R {
        try unsafe body(UnsafeBufferPointer(start: buffer.baseAddress, count: countStorage))
    }

    /// Consumes the sink and returns its written bytes as a `[UInt8]`.
    @inlinable
    public consuming func finish() -> [UInt8] {
        let n = countStorage
        guard n > 0, let src = unsafe buffer.baseAddress else { return [] }
        return unsafe [UInt8](unsafeUninitializedCapacity: n) { out, initialized in
            if let dst = out.baseAddress {
                unsafe dst.initialize(from: src, count: n)
            }
            initialized = n
        }
    }

    /// Copies the written bytes into a new `[UInt8]` without consuming the sink.
    @inlinable
    public func copyBytes() -> [UInt8] {
        let n = countStorage
        guard n > 0, let src = unsafe buffer.baseAddress else { return [] }
        return unsafe [UInt8](unsafeUninitializedCapacity: n) { out, initialized in
            if let dst = out.baseAddress {
                unsafe dst.initialize(from: src, count: n)
            }
            initialized = n
        }
    }
}
