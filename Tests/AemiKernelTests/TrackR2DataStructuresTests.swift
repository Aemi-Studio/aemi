import AemiKernel
import Testing

@Suite("Track R2 Kernel Data Structures: FoldHash, BinaryFuse8, RoaringBitmap, HLC")
struct TrackR2DataStructuresTests {
    @Test func `FoldHash produces distinct deterministic hashes across all key lengths`() {
        var seen = Set<UInt64>()
        for len in 0 ... 96 {
            let bytes = (0 ..< len).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ len) }
            let h1 = FoldHash.hash(bytes)
            let h2 = FoldHash.hash(bytes)
            #expect(h1 == h2)
            seen.insert(h1)
        }
        #expect(seen.count == 97)
    }

    @Test func `BinaryFuse8 guarantees 100 percent recall and under 1 percent FPR at ~9 bits per key`() throws {
        var rng = SplitMix64(seed: 0xBF08_CAFE)
        let n = 10_000
        let keys = (0 ..< n).map { _ in rng.next() }
        let filter = try #require(BinaryFuse8(keys: keys))

        // 0% false negatives
        for key in keys {
            #expect(filter.contains(key))
        }
        // Check empirical FPR over 20,000 non-member keys (theory ~0.39%).
        var fp = 0
        for _ in 0 ..< 20_000 where filter.contains(rng.next()) {
            fp += 1
        }
        let fpr = Double(fp) / 20_000.0
        #expect(fpr < 0.01, "Expected FPR < 1%, got \(fpr)")
        #expect(Double(filter.byteCount * 8) / Double(n) < 10.5)
    }

    @Test func `RoaringBitmap transitions between array and bitset containers with exact set algebra`() {
        var a = RoaringBitmap()
        var b = RoaringBitmap()
        // Dense chunk 0 (> 4096 entries -> bitset) + sparse chunk 5 (array).
        for i in UInt32(0) ..< 5000 { a.insert(i * 2) }
        for i in UInt32(0) ..< 5000 { b.insert(i * 2 + 1) }
        for i in UInt32(0) ..< 1000 { b.insert(i * 2) }
        a.insert((5 << 16) | 42)
        b.insert((5 << 16) | 42)
        b.insert((5 << 16) | 99)

        #expect(a.cardinality == 5001)
        #expect(b.cardinality == 6002)
        let inter = a.intersection(b)
        #expect(inter.cardinality == 1001)
        #expect(inter.contains(0))
        #expect(inter.contains(1998))
        #expect(!inter.contains(2000))
        #expect(inter.contains((5 << 16) | 42))

        let uni = a.union(b)
        #expect(uni.cardinality == 10_002)
        #expect(uni.contains((5 << 16) | 99))
    }

    @Test func `HybridLogicalClock maintains strict causal monotonicity and rejects excessive drift`() throws {
        var nodeA = HybridLogicalClock(nodeID: 1, initialPhysicalMillis: 1000)
        var nodeB = HybridLogicalClock(nodeID: 2, initialPhysicalMillis: 1000)

        let t1 = try nodeA.send(nowMillis: 1000)
        let t2 = try nodeA.send(nowMillis: 1000)
        #expect(t1 < t2)

        let t3 = try nodeB.receive(remote: t2, nowMillis: 990)  // local wall clock behind remote
        #expect(t2 < t3)
        #expect(t3.physicalMillis == t2.physicalMillis)

        let farFuture = HLCTimestamp(physicalMillis: 1_000_000, logical: 0, nodeID: 9)
        #expect(throws: HybridLogicalClock.ClockError.excessiveDrift(driftMillis: 999_000)) {
            _ = try nodeB.receive(remote: farFuture, nowMillis: 1000)
        }
    }
}
