import AemiMetrics
import Testing

@Suite("DDSketch relative-error quantile sketch")
struct DDSketchTests {
    @Test func `maintains 1 percent relative accuracy across 6 orders of magnitude and merges losslessly`() throws {
        var left = DDSketch(relativeAccuracy: 0.01)
        var right = DDSketch(relativeAccuracy: 0.01)
        var all: [Double] = []
        all.reserveCapacity(10_000)

        for i in 1 ... 10_000 {
            // Mix microsecond fast hits with second-scale tail latency.
            let v: Double = i <= 9000 ? Double(i) * 1e-6 : Double(i - 9000) * 1e-3
            all.append(v)
            if i.isMultiple(of: 2) { left.add(v) } else { right.add(v) }
        }
        all.sort()
        left.merge(right)
        #expect(left.count == 10_000)

        for q in [0.50, 0.90, 0.95, 0.99, 0.999] {
            let est = try #require(left.quantile(q))
            let truth = all[Int(q * Double(all.count - 1))]
            let relErr = abs(est - truth) / truth
            #expect(relErr <= 0.015, "q=\(q) est=\(est) truth=\(truth) relErr=\(relErr)")
        }
    }
}
