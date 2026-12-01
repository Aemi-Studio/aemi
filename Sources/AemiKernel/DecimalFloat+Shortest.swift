//
//  DecimalFloat+Shortest.swift
//  AemiKernel
//
//  Schubfach shortest round-trip decimal conversion for IEEE-754 binary64 `Double`
//  (Raffaello Giulietti, "The Schubfach way to render doubles", 2020).
//
//  Replaces Ryu `d2s`'s division-by-10 interval-shortening loop (`vr /= 10; vp /= 10; vm /= 10`)
//  with O(1) 128-bit multiplication and at most ONE division by 10 — and reuses `DecimalFloat`'s
//  existing `detailedPowersOfTen` table (`W(K) = floor(10^K * 2^(127 - floor(K * log2 10)))`) via
//  the exact identity `g(K) = (W(K) >> 1) + 1`, so zero new static tables are added.
//
//  Contract (unchanged):
//  - `shortestDouble(_:)` returns `(negative, significand, exponent)` for any finite `Double` `v`,
//    with `significand == 0` for `±0.0`, else `significand % 10 != 0` and
//    `Double(significand * 10^exponent) == |v|` with minimum decimal digit count and
//    round-to-even tie breaking (bit-identical to Swift's `Double.description`).
//  - Pure Swift, zero heap allocation, Embedded-Swift compatible, strict memory safety.
//

extension DecimalFloat {
    /// Giulietti's `rop(g, cp)`: computes `floor(cp * g / 2^128)` with a sticky bit in bit 0,
    /// where `g = (g1 << 64) | g0` (`2^126 <= g < 2^127`) and `cp <= 2^60`.
    @inline(__always)
    private static func schubfachRop(g1: UInt64, g0: UInt64, cp: UInt64) -> UInt64 {
        let x1 = g0.multipliedFullWidth(by: cp).high
        let (y1, y0) = g1.multipliedFullWidth(by: cp)
        let (sum0, carry) = y0.addingReportingOverflow(x1)
        let sum1 = y1 &+ (carry ? 1 : 0)
        return sum1 | (sum0 != 0 ? 1 : 0)
    }

    @inline(__always)
    private static func schubfachTieBreak(vb: UInt64, candidate: UInt64, mid: UInt64) -> UInt64 {
        if vb < mid { return candidate }
        if vb > mid { return candidate &+ 1 }
        return (candidate & 1) == 0 ? candidate : candidate &+ 1
    }

    @inline(__always)
    private static func stripTrailingZeros(_ rawSig: UInt64, _ rawExp: Int) -> (UInt64, Int) {
        var sig = rawSig
        var exp = rawExp
        while sig.isMultiple(of: 10) {
            sig /= 10
            exp &+= 1
        }
        return (sig, exp)
    }

    /// The shortest round-trip decimal for a finite `v` (Schubfach). See the file contract.
    public static func shortestDouble(_ v: Double) -> (negative: Bool, significand: UInt64, exponent: Int) {
        let bits = v.bitPattern
        let negative = (bits >> 63) != 0
        let ieeeExponent = Int((bits >> 52) & 0x7FF)
        let ieeeMantissa = bits & 0x000F_FFFF_FFFF_FFFF
        if ieeeExponent == 0 && ieeeMantissa == 0 { return (negative, 0, 0) }

        let q: Int
        let c: UInt64
        let isIrregular: Bool
        if ieeeExponent != 0 {
            q = ieeeExponent &- 1075
            c = (UInt64(1) << 52) | ieeeMantissa
            isIrregular = (ieeeMantissa == 0 && ieeeExponent > 1)
        } else {
            q = -1074
            c = ieeeMantissa
            isIrregular = false
        }

        let cb = c << 2
        let outEven = (c & 1) == 0
        let k = isIrregular ? ((q &* 315_653 &- 131_008) >> 20) : ((q &* 315_653) >> 20)
        let negK = -k
        let h = q &+ ((negK &* 217_706) >> 16) &+ 2

        // Derive Schubfach's g(K) = floor(10^K * 2^(126 - beta)) + 1 from Eisel-Lemire's W(K).
        let idx = (negK &+ 348) &* 2
        let wLo = detailedPowersOfTen[idx]
        let wHi = detailedPowersOfTen[idx &+ 1]
        var g1 = wHi >> 1
        let (g0, carry) = (((wHi & 1) << 63) | (wLo >> 1)).addingReportingOverflow(1)
        if carry { g1 &+= 1 }

        let vb = schubfachRop(g1: g1, g0: g0, cp: cb << h)
        let lower = schubfachRop(g1: g1, g0: g0, cp: (cb &- (isIrregular ? 1 : 2)) << h) &+ (outEven ? 0 : 1)
        let upper = schubfachRop(g1: g1, g0: g0, cp: (cb &+ 2) << h) &- (outEven ? 0 : 1)

        // Try the shorter candidate (one fewer decimal digit): t = floor((vb >> 2) / 10).
        let s = vb >> 2
        let t = s / 10
        if t != 0 {
            let sp10 = t &* 10
            let downIn = (sp10 << 2) >= lower
            let upIn = ((sp10 &+ 10) << 2) <= upper
            if downIn || upIn {
                let raw =
                    downIn != upIn
                    ? (t &+ (upIn ? 1 : 0)) : schubfachTieBreak(vb: vb, candidate: t, mid: (sp10 << 2) &+ 20)
                let (sig, exp) = stripTrailingZeros(raw, k &+ 1)
                return (negative, sig, exp)
            }
        }
        let downIn = (s << 2) >= lower
        let upIn = ((s &+ 1) << 2) <= upper
        let raw = downIn != upIn ? (s &+ (upIn ? 1 : 0)) : schubfachTieBreak(vb: vb, candidate: s, mid: (s << 2) &+ 2)
        let (sig, exp) = stripTrailingZeros(raw, k)
        return (negative, sig, exp)
    }
}
