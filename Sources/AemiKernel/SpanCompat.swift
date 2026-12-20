/// Zero-cost `Span` / `MutableSpan` / `RawSpan` borrowing helpers that work on macOS 15.0+, iOS 18.0+,
/// tvOS 18.0+, watchOS 11.0+, visionOS 2.0+, and Linux (`x86_64` & `arm64`) under `StrictMemorySafety`.
///
/// The Swift standard library back-deploys `Span`, `MutableSpan`, `RawSpan`, and `UnsafeBufferPointer.span`
/// to macOS 15 / iOS 18, while the convenience properties `Array.span`, `ContiguousArray.span`, and
/// `String.utf8Span` require the macOS 26 / iOS 26 OS runtime. These scoped helpers dispatch to native
/// `.span` on macOS 26+ / Linux and borrow through `withUnsafeBufferPointer` on macOS 15–25 / iOS 18–25,
/// keeping every consumer strictly lifetime-bound and bounds-checked.
extension Array {
    /// Borrows the array's contiguous storage as a lifetime-bounded `Span<Element>`.
    @inlinable
    @inline(__always)
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) throws(E) -> R {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            return try body(self.span)
        }
        return try withUnsafeBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is valid for the duration of `body` and `Span` is non-escaping.
            try unsafe body(Span(_unsafeElements: buffer))
        }
    }

    /// Borrows the array's contiguous storage mutably as a lifetime-bounded `MutableSpan<Element>`.
    @inlinable
    @inline(__always)
    public mutating func withMutableSpan<R, E: Error>(_ body: (inout MutableSpan<Element>) throws(E) -> R) throws(E)
        -> R
    {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            var span = self.mutableSpan
            return try body(&span)
        }
        return try withUnsafeMutableBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is uniquely borrowed for the duration of `body` and `MutableSpan` is non-escaping.
            var span = unsafe MutableSpan(_unsafeElements: buffer)
            return try body(&span)
        }
    }
}

extension Array where Element == UInt8 {
    /// Borrows the byte array as a lifetime-bounded `RawSpan`.
    @inlinable
    @inline(__always)
    public func withRawSpan<R, E: Error>(_ body: (RawSpan) throws(E) -> R) throws(E) -> R {
        try withUnsafeBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is valid for the duration of `body` and `RawSpan` is non-escaping.
            let raw = UnsafeRawBufferPointer(buffer)
            return try unsafe body(RawSpan(_unsafeBytes: raw))
        }
    }
}

extension ContiguousArray {
    /// Borrows the array's contiguous storage as a lifetime-bounded `Span<Element>`.
    @inlinable
    @inline(__always)
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) throws(E) -> R {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            return try body(self.span)
        }
        return try withUnsafeBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is valid for the duration of `body` and `Span` is non-escaping.
            try unsafe body(Span(_unsafeElements: buffer))
        }
    }

    /// Borrows the array's contiguous storage mutably as a lifetime-bounded `MutableSpan<Element>`.
    @inlinable
    @inline(__always)
    public mutating func withMutableSpan<R, E: Error>(_ body: (inout MutableSpan<Element>) throws(E) -> R) throws(E)
        -> R
    {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            var span = self.mutableSpan
            return try body(&span)
        }
        return try withUnsafeMutableBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is uniquely borrowed for the duration of `body` and `MutableSpan` is non-escaping.
            var span = unsafe MutableSpan(_unsafeElements: buffer)
            return try body(&span)
        }
    }
}

extension ArraySlice {
    /// Borrows the slice's contiguous storage as a lifetime-bounded `Span<Element>`.
    @inlinable
    @inline(__always)
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) throws(E) -> R {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            return try body(self.span)
        }
        return try withUnsafeBufferPointer { buffer throws(E) -> R in
            // SAFETY: `buffer` is valid for the duration of `body` and `Span` is non-escaping.
            try unsafe body(Span(_unsafeElements: buffer))
        }
    }
}

extension String {
    /// Borrows the string's UTF-8 bytes as a lifetime-bounded `Span<UInt8>` (zero-copy for native UTF-8 strings;
    /// copies once for bridged foreign strings).
    @inlinable
    public func withUTF8Span<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        #if !_pointerBitWidth(_32)
            if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
                let utf8 = self.utf8Span
                return try body(utf8.span)
            }
        #endif
        var result: Result<R, E>?
        _ = self.utf8.withContiguousStorageIfAvailable { buffer in
            // SAFETY: `buffer` is valid for the duration of this closure and `Span` is non-escaping.
            result = Result { () throws(E) -> R in try unsafe body(Span(_unsafeElements: buffer)) }
        }
        if let result { return try result.get() }
        let copy = Array(self.utf8)
        return try copy.withSpan(body)
    }
}

extension Substring {
    /// Borrows the substring's UTF-8 bytes as a lifetime-bounded `Span<UInt8>` (zero-copy for native UTF-8 substrings;
    /// copies once for bridged foreign substrings).
    @inlinable
    public func withUTF8Span<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        var result: Result<R, E>?
        _ = unsafe self.utf8.withContiguousStorageIfAvailable { buffer in
            // SAFETY: `buffer` is valid for the duration of this closure and `Span` is non-escaping.
            result = Result { () throws(E) -> R in try unsafe body(Span(_unsafeElements: buffer)) }
        }
        if let result { return try result.get() }
        let copy = Array(self.utf8)
        return try copy.withSpan(body)
    }
}
