import AemiRuntime
import Foundation
import Testing

@Suite("Wave 0B Runtime: S3-FIFO, SPSCRing, GCRA & 4-ary DeadlineWheel")
struct Wave0BRuntimeTests {
    @Test func `S3-FIFO beats classic LRU on scan-heavy working set`() {
        let cap = 256
        var s3 = BoundedS3FIFO<Int, Int>(capacity: cap)
        var lru = BoundedLRU<Int, Int>(capacity: cap)

        // Warm 180 hot working-set items (accessed twice each so S3-FIFO promotes them to Main).
        for k in 0 ..< 180 {
            s3.set(k, forKey: k)
            _ = lru.insert(k, forKey: k)
        }
        for k in 0 ..< 180 {
            _ = s3.get(k)
            _ = lru.touchedValue(forKey: k)
        }

        // Sequential one-hit-wonder scan of 500 cold keys (e.g., filesystem extent scan or HTTP crawl).
        for cold in 10_000 ..< 10_500 {
            s3.set(cold, forKey: cold)
            _ = lru.insert(cold, forKey: cold)
        }

        // Measure survival of the 180 hot working-set keys!
        var s3Hits = 0
        var lruHits = 0
        for k in 0 ..< 180 {
            if s3.get(k) != nil { s3Hits += 1 }
            if lru.value(forKey: k) != nil { lruHits += 1 }
        }
        #expect(s3Hits > lruHits, "S3-FIFO (\(s3Hits)/180) must dramatically outlast LRU (\(lruHits)/180) after scan")
        #expect(s3.count <= cap)
    }

    @Test func `SPSCRing transfers 200k ordered messages lock-free across two threads`() async {
        let ring = SPSCRing<Int>(minimumCapacity: 1024)
        let total = 200_000

        let producer = Task.detached {
            for i in 0 ..< total {
                while !ring.push(i) {
                    await Task.yield()
                }
            }
        }
        let consumer = Task.detached { () -> Bool in
            for expected in 0 ..< total {
                while true {
                    if let got = ring.pop() {
                        if got != expected { return false }
                        break
                    }
                    await Task.yield()
                }
            }
            return true
        }
        await producer.value
        let ok = await consumer.value
        #expect(ok)
        #expect(ring.isEmpty)
    }

    @Test func `GCRALimiter enforces burst and sustained rate with exact retry-after`() {
        var gcra = GCRALimiter(emissionInterval: .milliseconds(100), burst: 3)
        // Burst of 3 at t=0 succeeds; 4th is rejected with 100ms retry-after.
        #expect(gcra.allow(at: .zero) == nil)
        #expect(gcra.allow(at: .zero) == nil)
        #expect(gcra.allow(at: .zero) == nil)
        let retry = gcra.allow(at: .zero)
        #expect(retry == .milliseconds(100))
        // At t=100ms, 1 token has replenished.
        #expect(gcra.allow(at: .milliseconds(100)) == nil)
        #expect(gcra.allow(at: .milliseconds(100)) == .milliseconds(100))
    }

    @Test func `DeadlineWheel leeway coalesces onto earlier existing wakeup`() {
        let wheel = DeadlineWheel()
        let h1 = wheel.register { .keepWatching }
        let h2 = wheel.register { .keepWatching }
        wheel.arm(h1, until: .milliseconds(900))
        // h2 asks for 1000ms with 200ms leeway -> coalesces onto h1's 900ms wakeup!
        wheel.arm(h2, until: .milliseconds(1000), leeway: .milliseconds(200))
        let fired = wheel.fireLapsed(at: .milliseconds(900))
        #expect(!fired.isEmpty)
        #expect(wheel.hasLapsed(h1))
        #expect(wheel.hasLapsed(h2))
        #expect(wheel.isEmpty)
    }
}
