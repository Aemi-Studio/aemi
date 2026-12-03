/// 3-wise Binary Fuse Filter with 8-bit fingerprints (Thomas Mueller Graf & Daniel Lemire,
/// ACM Journal of Experimental Algorithmics 2022: *Binary Fuse Filters: Fast and Smaller Than Xor Filters*).
///
/// Achieves ~9.04 bits/key (~0.39% false-positive rate, zero false negatives) with **3 cache-local
/// array reads and 2 XORs per membership query** — ~35%–45% smaller than a classic Bloom filter at
/// the same false-positive rate. Deterministic construction seeded via `SplitMix64`.
public struct BinaryFuse8: Sendable, Equatable {
    private let seed: UInt64
    private let segmentLength: UInt32
    private let segmentLengthMask: UInt32
    private let segmentCountMinusTwo: UInt32
    private let fingerprints: ContiguousArray<UInt8>

    /// Number of 8-bit fingerprint slots stored (memory footprint in bytes).
    public var byteCount: Int { fingerprints.count }

    /// Constructs a static `BinaryFuse8` filter over a set of unique 64-bit keys.
    /// Returns `nil` only if peeling fails after 64 deterministic reseeds.
    public init?(keys: [UInt64]) {
        guard !keys.isEmpty else {
            self.seed = 0
            self.segmentLength = 1
            self.segmentLengthMask = 0
            self.segmentCountMinusTwo = 0
            self.fingerprints = []
            return
        }
        let unique = Array(Set(keys))
        let size = unique.count

        // Graf & Lemire (2022) arity-3 segment sizing formula.
        let arity = 3
        let segLen: UInt32
        if size < 4 {
            segLen = 4
        } else {
            let logApprox = Int.bitWidth - 1 - size.leadingZeroBitCount
            let shift = Swift.max(2, Swift.min(18, (logApprox * 100) / 150))
            segLen = 1 << shift
        }
        let segMask = segLen - 1
        // 1.13× overhead + 2 boundary segments per Graf & Lemire (2022) Table 1.
        let sizeFactor: Double = size < 100 ? 1.5 : (size < 1000 ? 1.25 : 1.13)
        let rawCap = Swift.max(Int(segLen) * arity, Int((Double(size) * sizeFactor).rounded(.up)))
        let segCount = Swift.max(arity, (rawCap + Int(segLen) - 1) / Int(segLen) + 2)
        let arrayLength = segCount * Int(segLen)
        let segCountMinus2 = UInt32(segCount - 2)

        var rng = SplitMix64(seed: 0xBF08_2022_0000_0001 ^ UInt64(size))
        var t2count = [UInt8](repeating: 0, count: arrayLength)
        var t2hash = [UInt64](repeating: 0, count: arrayLength)
        var alone = [UInt32](repeating: 0, count: arrayLength)
        var reverseOrder = [UInt64](repeating: 0, count: size)
        var reverseH = [UInt8](repeating: 0, count: size)

        for _ in 0 ..< 64 {
            let trialSeed = rng.next()
            for i in 0 ..< arrayLength {
                t2count[i] = 0
                t2hash[i] = 0
            }
            var overflow = false
            for key in unique {
                let h = Self.mix(key, seed: trialSeed)
                let (h0, h1, h2) = Self.slots(h, segLen: segLen, segMask: segMask, segCountMinus2: segCountMinus2)
                let i0 = Int(h0)
                let i1 = Int(h1)
                let i2 = Int(h2)
                if t2count[i0] == 255 || t2count[i1] == 255 || t2count[i2] == 255 {
                    overflow = true
                    break
                }
                t2count[i0] &+= 1
                t2hash[i0] ^= h
                t2count[i1] &+= 1
                t2hash[i1] ^= h
                t2count[i2] &+= 1
                t2hash[i2] ^= h
            }
            if overflow { continue }

            var aloneCount = 0
            for i in 0 ..< arrayLength where t2count[i] == 1 {
                alone[aloneCount] = UInt32(i)
                aloneCount += 1
            }

            var stackSize = 0
            while aloneCount > 0 {
                aloneCount -= 1
                let idx = Int(alone[aloneCount])
                guard t2count[idx] == 1 else { continue }
                let h = t2hash[idx]
                let (h0, h1, h2) = Self.slots(h, segLen: segLen, segMask: segMask, segCountMinus2: segCountMinus2)
                let found: UInt8 = idx == Int(h0) ? 0 : (idx == Int(h1) ? 1 : 2)
                reverseOrder[stackSize] = h
                reverseH[stackSize] = found
                stackSize += 1

                for s in [Int(h0), Int(h1), Int(h2)] {
                    t2hash[s] ^= h
                    t2count[s] &-= 1
                    if t2count[s] == 1 {
                        alone[aloneCount] = UInt32(s)
                        aloneCount += 1
                    }
                }
            }

            if stackSize == size {
                var fp = ContiguousArray<UInt8>(repeating: 0, count: arrayLength)
                for i in stride(from: size - 1, through: 0, by: -1) {
                    let h = reverseOrder[i]
                    let (h0, h1, h2) = Self.slots(h, segLen: segLen, segMask: segMask, segCountMinus2: segCountMinus2)
                    let f = Self.fingerprint(h)
                    switch reverseH[i] {
                        case 0: fp[Int(h0)] = f ^ fp[Int(h1)] ^ fp[Int(h2)]
                        case 1: fp[Int(h1)] = f ^ fp[Int(h0)] ^ fp[Int(h2)]
                        default: fp[Int(h2)] = f ^ fp[Int(h0)] ^ fp[Int(h1)]
                    }
                }
                self.seed = trialSeed
                self.segmentLength = segLen
                self.segmentLengthMask = segMask
                self.segmentCountMinusTwo = segCountMinus2
                self.fingerprints = fp
                return
            }
        }
        return nil
    }

    /// Returns `true` if `key` may be in the set (100% recall, ~0.39% false-positive rate).
    @inline(__always)
    public func contains(_ key: UInt64) -> Bool {
        guard !fingerprints.isEmpty else { return false }
        let h = Self.mix(key, seed: seed)
        let (h0, h1, h2) = Self.slots(
            h,
            segLen: segmentLength,
            segMask: segmentLengthMask,
            segCountMinus2: segmentCountMinusTwo
        )
        let combined = fingerprints[Int(h0)] ^ fingerprints[Int(h1)] ^ fingerprints[Int(h2)]
        return combined == Self.fingerprint(h)
    }

    @inline(__always)
    private static func mix(_ key: UInt64, seed: UInt64) -> UInt64 {
        var z = key &+ seed
        z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z &>> 31)
    }

    @inline(__always)
    private static func fingerprint(_ hash: UInt64) -> UInt8 {
        UInt8(truncatingIfNeeded: hash ^ (hash &>> 32))
    }

    /// Places `(h0, h1, h2)` in three strictly disjoint consecutive segments `[segIdx, segIdx+1, segIdx+2]`
    /// per Graf & Lemire (ACM JEA 2022) — guarantees `h0 < h1 < h2 < arrayLength` with zero self-collisions.
    @inline(__always)
    private static func slots(
        _ hash: UInt64,
        segLen: UInt32,
        segMask: UInt32,
        segCountMinus2: UInt32
    ) -> (UInt32, UInt32, UInt32) {
        let segIdx = UInt32(truncatingIfNeeded: hash.multipliedFullWidth(by: UInt64(segCountMinus2)).high)
        let h0 = segIdx &* segLen &+ (UInt32(truncatingIfNeeded: hash) & segMask)
        let h1 = (segIdx &+ 1) &* segLen &+ (UInt32(truncatingIfNeeded: hash &>> 16) & segMask)
        let h2 = (segIdx &+ 2) &* segLen &+ (UInt32(truncatingIfNeeded: hash &>> 32) & segMask)
        return (h0, h1, h2)
    }
}
