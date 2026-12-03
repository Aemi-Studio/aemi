import AemiMetrics
import Testing

@Suite("HyperLogLog++ and Count-Min Sketch")
struct HyperLogLogAndCMSTests {
    private static func nextU64(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @Test func `HyperLogLog estimates cardinality within 5 percent and merges losslessly`() {
        var left = HyperLogLog(precision: 12)
        var right = HyperLogLog(precision: 12)
        var rng: UInt64 = 0x484C_4C00

        for i in 0 ..< 25_000 {
            let h = Self.nextU64(&rng)
            if i.isMultiple(of: 2) { left.addHash(h) } else { right.addHash(h) }
        }
        left.merge(right)
        let err = abs(left.estimate - 25_000.0) / 25_000.0
        #expect(err < 0.05, "HLL estimate=\(left.estimate) error=\(err)")
    }

    @Test func `CountMinSketch never underestimates true frequency and isolates heavy hitters`() {
        var cms = CountMinSketch(width: 1024, depth: 4)
        var rng: UInt64 = 0xC001_CAFE
        let heavyKey: UInt64 = 0xDEAD_BEEF_1234_5678
        cms.increment(hash: heavyKey, by: 500)
        for _ in 0 ..< 2000 {
            cms.increment(hash: Self.nextU64(&rng), by: 1)
        }
        let estHeavy = cms.estimate(hash: heavyKey)
        #expect(estHeavy >= 500 && estHeavy <= 510)
    }
}
