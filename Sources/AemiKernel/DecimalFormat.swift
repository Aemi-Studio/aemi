/// Fast decimal integer & floating-point formatting and exact integer parsing over UTF-8 bytes.
///
/// Formatting uses a 200-byte two-digit lookup table (`00`..`99`), halving the number of divisions
/// relative to single-digit `% 10` loops and writing straight into a ``ByteSink`` (one capacity
/// check, zero CoW checks, zero heap allocation). Shared by JSON, TOML, YAML, CSV, and HTTP.
///
/// Parsing provides `@inlinable` exact signed/unsigned integer parsing (zero witness-table dispatch
/// across module boundaries) with a fast `Int64`/`UInt64` core.
public enum DecimalFormat {
    /// Pairs of ASCII digits for `00`…`99` as a compile-time constant `StaticString` (zero global
    /// initializer / `unsafeMutableAddressor`, zero heap allocation, zero bounds check).
    // swiftlint:disable:next line_length
    @usableFromInline static let digitPairs: StaticString =
        "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

    /// Writes `value` (unsigned 64-bit) as ASCII decimal digits into `out`, returning the byte count (1…20).
    /// - Precondition: `out` has room for at least 20 writable bytes.
    @inlinable
    @inline(__always)
    @unsafe
    public static func writeUInt64(_ value: UInt64, to out: UnsafeMutablePointer<UInt8>) -> Int {
        if value < 10 {
            unsafe out[0] = 0x30 &+ UInt8(truncatingIfNeeded: value)
            return 1
        }
        if value < 100 {
            let idx = Int(value) &* 2
            unsafe out[0] = digitPairs.utf8Start[idx]
            unsafe out[1] = digitPairs.utf8Start[idx &+ 1]
            return 2
        }
        if value < 10_000 {
            let hi = Int(value / 100)
            let lo = Int(value &- UInt64(hi) &* 100)
            let loIdx = lo &* 2
            guard hi < 10 else {
                let hiIdx = hi &* 2
                unsafe out[0] = digitPairs.utf8Start[hiIdx]
                unsafe out[1] = digitPairs.utf8Start[hiIdx &+ 1]
                unsafe out[2] = digitPairs.utf8Start[loIdx]
                unsafe out[3] = digitPairs.utf8Start[loIdx &+ 1]
                return 4
            }
            unsafe out[0] = 0x30 &+ UInt8(truncatingIfNeeded: hi)
            unsafe out[1] = digitPairs.utf8Start[loIdx]
            unsafe out[2] = digitPairs.utf8Start[loIdx &+ 1]
            return 3
        }
        // Write backwards into `out[0..<20]`, then shift left in place: zero extra stack allocation.
        var n = value
        var pos = 20
        while n >= 100 {
            let q = n / 100
            let r = Int(n &- q &* 100) &* 2
            n = q
            pos &-= 2
            unsafe out[pos] = digitPairs.utf8Start[r]
            unsafe out[pos &+ 1] = digitPairs.utf8Start[r &+ 1]
        }
        if n >= 10 {
            let r = Int(n) &* 2
            pos &-= 2
            unsafe out[pos] = digitPairs.utf8Start[r]
            unsafe out[pos &+ 1] = digitPairs.utf8Start[r &+ 1]
        } else {
            pos &-= 1
            unsafe out[pos] = 0x30 &+ UInt8(truncatingIfNeeded: n)
        }
        let len = 20 &- pos
        if pos > 0 {
            for k in 0 ..< len {
                unsafe out[k] = out[pos &+ k]
            }
        }
        return len
    }

    /// Writes `value` (signed 64-bit) as ASCII decimal digits into `out`, returning the byte count (1…20).
    /// - Precondition: `out` has room for at least 21 writable bytes.
    @inlinable
    @inline(__always)
    @unsafe
    public static func writeInt64(_ value: Int64, to out: UnsafeMutablePointer<UInt8>) -> Int {
        if value < 0 {
            unsafe out[0] = 0x2D
            let digits = unsafe writeUInt64(value.magnitude, to: out + 1)
            return 1 &+ digits
        }
        return unsafe writeUInt64(UInt64(bitPattern: value), to: out)
    }

    /// Appends any `FixedWidthInteger` as ASCII decimal into `sink`.
    @inlinable
    @inline(__always)
    public static func appendInteger<T: FixedWidthInteger>(_ value: T, to sink: inout ByteSink) {
        if T.bitWidth <= 64 {
            if T.isSigned {
                let v = Int64(value)
                unsafe sink.appendWriting(maxCount: 21) { out in
                    unsafe writeInt64(v, to: out)
                }
            } else {
                let v = UInt64(value)
                unsafe sink.appendWriting(maxCount: 20) { out in
                    unsafe writeUInt64(v, to: out)
                }
            }
            return
        }
        // > 64-bit (Int128 / UInt128)
        if T.isSigned && value < 0 { sink.append(0x2D) }
        var mag = value.magnitude
        if mag == 0 {
            sink.append(0x30)
            return
        }
        unsafe sink.appendWriting(maxCount: 40) { out in
            var pos = 40
            while mag > 0 {
                pos &-= 1
                unsafe out[pos] = 0x30 &+ UInt8(truncatingIfNeeded: mag % 10)
                mag /= 10
            }
            let len = 40 &- pos
            if pos > 0 {
                for k in 0 ..< len { unsafe out[k] = out[pos &+ k] }
            }
            return len
        }
    }

    /// Appends any `FixedWidthInteger` as ASCII decimal to a `[UInt8]`.
    @inlinable
    @inline(__always)
    public static func appendInteger<T: FixedWidthInteger>(_ value: T, to bytes: inout [UInt8]) {
        if T.bitWidth <= 64 {
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 21) { buf in
                guard let base = buf.baseAddress else { return }
                let len =
                    T.isSigned
                    ? unsafe writeInt64(Int64(value), to: base)
                    : unsafe writeUInt64(UInt64(value), to: base)
                unsafe bytes.append(contentsOf: UnsafeBufferPointer(start: base, count: len))
            }
            return
        }
        var sink = ByteSink(capacity: 40)
        appendInteger(value, to: &sink)
        unsafe sink.withUnsafeBytes { buf in unsafe bytes.append(contentsOf: buf) }
    }

    /// Parses an exact signed 64-bit integer from `p[offset ..< offset + length]` (optional leading
    /// `-` or `+`, ASCII digits only, full overflow check including `Int64.min`). `@inlinable` so
    /// callers across module boundaries never hit generic witness dispatch.
    @inlinable
    @inline(__always)
    @unsafe
    public static func parseExactInt64(
        _ p: UnsafePointer<UInt8>,
        offset: Int,
        length: Int
    ) -> Int64? {
        guard length > 0 else { return nil }
        var idx = offset
        let end = offset &+ length
        var neg = false
        let first = unsafe p[idx]
        if first == 0x2D {
            neg = true
            idx &+= 1
        } else if first == 0x2B {
            idx &+= 1
        }
        guard idx < end else { return nil }
        let digits = end &- idx
        // Up to 18 digits never overflows UInt64 or Int64 (max 9_223_372_036_854_775_807 = 19 digits).
        if digits <= 18 {
            var acc: UInt64 = 0
            while idx < end {
                let d = unsafe p[idx] &- 0x30
                guard d <= 9 else { return nil }
                acc = acc &* 10 &+ UInt64(d)
                idx &+= 1
            }
            return neg ? -Int64(bitPattern: acc) : Int64(bitPattern: acc)
        }
        // 19+ digits: check overflow carefully so Int64.min (-9223372036854775808) succeeds.
        var acc: UInt64 = 0
        let limit: UInt64 = neg ? 9_223_372_036_854_775_808 : 9_223_372_036_854_775_807
        while idx < end {
            let d = unsafe p[idx] &- 0x30
            guard d <= 9 else { return nil }
            let (m, o1) = acc.multipliedReportingOverflow(by: 10)
            let (a, o2) = m.addingReportingOverflow(UInt64(d))
            if o1 || o2 || a > limit { return nil }
            acc = a
            idx &+= 1
        }
        return neg ? Int64(bitPattern: 0 &- acc) : Int64(bitPattern: acc)
    }

    /// Parses an exact unsigned 64-bit integer from `p[offset ..< offset + length]` (optional leading
    /// `+`, ASCII digits only, full overflow check up to `UInt64.max`).
    @inlinable
    @inline(__always)
    @unsafe
    public static func parseExactUInt64(
        _ p: UnsafePointer<UInt8>,
        offset: Int,
        length: Int
    ) -> UInt64? {
        guard length > 0 else { return nil }
        var idx = offset
        let end = offset &+ length
        if unsafe p[idx] == 0x2B { idx &+= 1 }
        guard idx < end else { return nil }
        let digits = end &- idx
        if digits <= 19 {
            var acc: UInt64 = 0
            while idx < end {
                let d = unsafe p[idx] &- 0x30
                guard d <= 9 else { return nil }
                acc = acc &* 10 &+ UInt64(d)
                idx &+= 1
            }
            return acc
        }
        var acc: UInt64 = 0
        while idx < end {
            let d = unsafe p[idx] &- 0x30
            guard d <= 9 else { return nil }
            let (m, o1) = acc.multipliedReportingOverflow(by: 10)
            let (a, o2) = m.addingReportingOverflow(UInt64(d))
            if o1 || o2 { return nil }
            acc = a
            idx &+= 1
        }
        return acc
    }
}
