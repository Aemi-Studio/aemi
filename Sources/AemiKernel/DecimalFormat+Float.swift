extension DecimalFormat {
    /// Writes `e+NN` / `e-NN` (minimum 2 digits, JSON shortest style) into `out`.
    @inlinable
    @inline(__always)
    @unsafe
    static func writeJSONExponent(_ sciExp: Int, to out: UnsafeMutablePointer<UInt8>) -> Int {
        unsafe out[0] = 0x65  // 'e'
        unsafe out[1] = sciExp >= 0 ? 0x2B : 0x2D
        let absExp = sciExp < 0 ? -sciExp : sciExp
        if absExp < 10 {
            unsafe out[2] = 0x30
            unsafe out[3] = 0x30 &+ UInt8(truncatingIfNeeded: absExp)
            return 4
        }
        if absExp < 100 {
            let idx = absExp &* 2
            unsafe out[2] = digitPairs[idx]
            unsafe out[3] = digitPairs[idx &+ 1]
            return 4
        }
        let hi = absExp / 100
        let lo = (absExp &- hi &* 100) &* 2
        unsafe out[2] = 0x30 &+ UInt8(truncatingIfNeeded: hi)
        unsafe out[3] = digitPairs[lo]
        unsafe out[4] = digitPairs[lo &+ 1]
        return 5
    }

    /// Writes `d[0..<k]` with decimal point at `pointPos` (fixed notation) into `out`.
    @inlinable
    @inline(__always)
    @unsafe
    static func writeFixedDigits(
        _ d: UnsafePointer<UInt8>,
        count k: Int,
        pointPos: Int,
        requireFraction: Bool,
        to out: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var w = 0
        if pointPos <= 0 {
            unsafe out[0] = 0x30
            unsafe out[1] = 0x2E
            w = 2
            let zeros = -pointPos
            for z in 0 ..< zeros { unsafe out[w &+ z] = 0x30 }
            w &+= zeros
            for x in 0 ..< k { unsafe out[w &+ x] = d[x] }
            return w &+ k
        }
        if pointPos >= k {
            for x in 0 ..< k { unsafe out[x] = d[x] }
            w = k
            let zeros = pointPos &- k
            for z in 0 ..< zeros { unsafe out[w &+ z] = 0x30 }
            w &+= zeros
            if requireFraction {
                unsafe out[w] = 0x2E
                unsafe out[w &+ 1] = 0x30
                w &+= 2
            }
            return w
        }
        for x in 0 ..< pointPos { unsafe out[x] = d[x] }
        unsafe out[pointPos] = 0x2E
        let frac = k &- pointPos
        for x in 0 ..< frac { unsafe out[pointPos &+ 1 &+ x] = d[pointPos &+ x] }
        return k &+ 1
    }

    /// Formats a finite `Double`'s shortest round-trip decimal (`DecimalFloat.shortestDouble`) directly
    /// into `out` using the canonical JSON rule (fixed when scientific exponent is in `-4 ... 15`,
    /// always keeping a `.0` or exponent so a `Double` never reads as a bare integer). Returns bytes
    /// written (<= 32).
    /// - Precondition: `v.isFinite`; `out` has room for at least 32 writable bytes.
    @inlinable
    @unsafe
    public static func writeShortestDouble(_ v: Double, to out: UnsafeMutablePointer<UInt8>) -> Int {
        let (negative, significand, exponent) = DecimalFloat.shortestDouble(v)
        var w = 0
        if negative {
            unsafe out[0] = 0x2D
            w = 1
        }
        if significand == 0 {
            unsafe out[w] = 0x30
            unsafe out[w &+ 1] = 0x2E
            unsafe out[w &+ 2] = 0x30
            return w &+ 3
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 20) { digits in
            guard let d = digits.baseAddress else { return w }
            let k = unsafe writeUInt64(significand, to: d)
            let pointPos = exponent &+ k
            let sciExp = pointPos &- 1
            if sciExp >= -4 && sciExp <= 15 {
                let n = unsafe writeFixedDigits(d, count: k, pointPos: pointPos, requireFraction: true, to: out + w)
                return w &+ n
            }
            unsafe out[w] = d[0]
            w &+= 1
            if k > 1 {
                unsafe out[w] = 0x2E
                w &+= 1
                for x in 1 ..< k { unsafe out[w &+ x &- 1] = d[x] }
                w &+= k &- 1
            }
            let e = unsafe writeJSONExponent(sciExp, to: out + w)
            return w &+ e
        }
    }

    /// Formats a finite `Double` per ECMA-262 6.1.6.1.20 `Number::toString` straight into `out`
    /// (<= 32 bytes). Returns bytes written.
    /// - Precondition: `v.isFinite`; `out` has room for at least 32 writable bytes.
    @inlinable
    @unsafe
    public static func writeECMADouble(_ v: Double, to out: UnsafeMutablePointer<UInt8>) -> Int {
        let (negative, significand, exponent) = DecimalFloat.shortestDouble(v)
        if significand == 0 {
            unsafe out[0] = 0x30
            return 1
        }
        var w = 0
        if negative {
            unsafe out[0] = 0x2D
            w = 1
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 20) { digits in
            guard let d = digits.baseAddress else { return w }
            let k = unsafe writeUInt64(significand, to: d)
            let pointPos = exponent &+ k
            if pointPos > -6 && pointPos <= 21 {
                let n = unsafe writeFixedDigits(d, count: k, pointPos: pointPos, requireFraction: false, to: out + w)
                return w &+ n
            }
            unsafe out[w] = d[0]
            w &+= 1
            if k > 1 {
                unsafe out[w] = 0x2E
                w &+= 1
                for x in 1 ..< k { unsafe out[w &+ x &- 1] = d[x] }
                w &+= k &- 1
            }
            let sciExp = pointPos &- 1
            unsafe out[w] = 0x65
            unsafe out[w &+ 1] = sciExp >= 0 ? 0x2B : 0x2D
            w &+= 2
            let absExp = sciExp < 0 ? -sciExp : sciExp
            let expLen = unsafe writeUInt64(UInt64(absExp), to: out + w)
            return w &+ expLen
        }
    }

    /// Appends a finite `Double` formatted with ``writeShortestDouble(_:to:)`` into `sink`.
    @inlinable
    @inline(__always)
    public static func appendShortestDouble(_ v: Double, to sink: inout ByteSink) {
        unsafe sink.appendWriting(maxCount: 32) { out in
            unsafe writeShortestDouble(v, to: out)
        }
    }

    /// Appends a finite `Double` formatted with ``writeECMADouble(_:to:)`` into `sink`.
    @inlinable
    @inline(__always)
    public static func appendECMADouble(_ v: Double, to sink: inout ByteSink) {
        unsafe sink.appendWriting(maxCount: 32) { out in
            unsafe writeECMADouble(v, to: out)
        }
    }
}
