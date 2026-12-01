public import AemiKernels

// swiftlint:disable:next extension_access_modifier
extension ByteScan {
    // MARK: JSON-style string stops (control < 0x20, non-ASCII >= 0x80, quote, escape)

    /// The index in `buffer[start ..< end]` of the first string-stop byte (`< 0x20`, `>= 0x80`,
    /// `quote`, or `escape`), or the clamped end. Searches the first ``shortRun`` bytes with SWAR
    /// before calling the SIMD kernel, so short keys and strings never pay a cross-module call.
    @inlinable
    public static func firstIndexOfStringStop(
        in buffer: UnsafeBufferPointer<UInt8>,
        from start: Int,
        to end: Int = .max,
        quote: UInt8 = 0x22,
        escape: UInt8 = 0x5C
    ) -> Int {
        unsafe front(buffer, start, end) { word in
            SWAR.lessThan(word, 0x20) | SWAR.nonASCII(word) | SWAR.equals(word, quote) | SWAR.equals(word, escape)
        } kernel: { base, count in
            unsafe AemiKernels.indexOfStringStop(base: base, count: count, quote: quote, escape: escape)
        }
    }

    /// As ``firstIndexOfStringStop(in:from:to:quote:escape:)-(UnsafeBufferPointer<UInt8>,_,_,_,_)``
    /// over `[UInt8]`.
    @inlinable
    public static func firstIndexOfStringStop(
        in bytes: [UInt8],
        from start: Int,
        to end: Int = .max,
        quote: UInt8 = 0x22,
        escape: UInt8 = 0x5C
    ) -> Int {
        bytes.withUnsafeBufferPointer { buffer in
            unsafe firstIndexOfStringStop(in: buffer, from: start, to: end, quote: quote, escape: escape)
        }
    }

    /// The index in `buffer[start ..< end]` of the first control byte (`< 0x20`) or needle, or
    /// the clamped end.
    @inlinable
    // swiftlint:disable:next function_parameter_count
    public static func indexOfControlOrAny(
        in buffer: UnsafeBufferPointer<UInt8>,
        from start: Int,
        to end: Int,
        _ n0: UInt8,
        _ n1: UInt8,
        _ n2: UInt8,
        _ n3: UInt8,
        _ n4: UInt8
    ) -> Int {
        unsafe front(buffer, start, end) { word in
            SWAR.lessThan(word, 0x20) | SWAR.equals(word, n0) | SWAR.equals(word, n1) | SWAR.equals(word, n2)
                | SWAR.equals(word, n3) | SWAR.equals(word, n4)
        } kernel: { base, count in
            unsafe AemiKernels.indexOfControlOrAny(base: base, count: count, n0, n1, n2, n3, n4)
        }
    }
}
