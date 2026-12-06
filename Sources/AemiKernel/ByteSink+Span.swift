extension ByteSink {
    /// Appends a borrowed `RawSpan` into the sink without intermediate copies.
    @inlinable
    @inline(__always)
    public mutating func append(_ source: RawSpan) {
        guard source.byteCount > 0 else { return }
        source.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            // SAFETY: `raw` is borrowed for the duration of `withUnsafeBytes` and has `raw.count` readable bytes.
            unsafe append(bytes: base.assumingMemoryBound(to: UInt8.self), count: raw.count)
        }
    }

    /// Appends a borrowed `Span<UInt8>` into the sink without intermediate copies.
    @inlinable
    @inline(__always)
    public mutating func append(_ source: Span<UInt8>) {
        guard !source.isEmpty else { return }
        source.withUnsafeBufferPointer { buf in
            unsafe append(buf)
        }
    }

    /// Borrows the written bytes as a lifetime-bounded `RawSpan` without copying.
    @inlinable
    public func withRawSpan<R, E: Error>(_ body: (RawSpan) throws(E) -> R) throws(E) -> R {
        // SAFETY: `buffer` is uniquely owned by `self` and initialized for `0 ..< countStorage` bytes
        // for the entire duration of `body`.
        let raw = unsafe UnsafeRawBufferPointer(start: buffer.baseAddress, count: countStorage)
        return try unsafe body(RawSpan(_unsafeBytes: raw))
    }

    /// Borrows the written bytes as a lifetime-bounded `Span<UInt8>` without copying.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        // SAFETY: `buffer` is uniquely owned by `self` and initialized for `0 ..< countStorage` bytes
        // for the entire duration of `body`.
        let buf = unsafe UnsafeBufferPointer<UInt8>(start: buffer.baseAddress, count: countStorage)
        return try unsafe body(Span(_unsafeElements: buf))
    }
}
