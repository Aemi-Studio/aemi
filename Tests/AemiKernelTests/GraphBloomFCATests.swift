import AemiKernel
import Testing

@Suite("Graph, Bloom, FCA & ByteSink Escaping")
struct GraphBloomFCATests {
    @Test("Picard maximumWeightClosure obeys dependencies and matches brute-force optimum")
    func picardMatchesBruteForce() {
        // 6-node DAG with positive & negative weights and implications u -> v.
        let weights = [10, -12, 8, -3, 5, -7]
        let deps: [[Int]] = [
            [],  // 0
            [0],  // 1 -> 0
            [1],  // 2 -> 1 (forces taking -12 + 10 = -2, so 2+1+0 = +6 > 0, wait: 8-12+10 = +6 vs just {0}=10!)
            [0],  // 3 -> 0
            [3],  // 4 -> 3 (5 - 3 = +2 > 0, worth taking with 0!)
            [4]  // 5 -> 4
        ]
        let solved = MinimumWeightClosure.maximumWeightClosure(weights: weights, dependencies: deps)

        // Verify closure property: u in S and u -> v => v in S.
        for u in 0 ..< weights.count where solved[u] {
            for v in deps[u] {
                #expect(solved[v], "Closure violated: \(u) -> \(v)")
            }
        }

        // Brute-force optimal closed set over all 2^6 subsets.
        var bestSum = Int.min
        for mask in 0 ..< (1 << weights.count) {
            var closed = true
            var sum = 0
            for u in 0 ..< weights.count where (mask & (1 << u)) != 0 {
                sum += weights[u]
                for v in deps[u] where (mask & (1 << v)) == 0 {
                    closed = false
                    break
                }
                if !closed { break }
            }
            if closed && sum > bestSum { bestSum = sum }
        }
        let solvedSum = zip(weights, solved).reduce(0) { $1.1 ? $0 + $1.0 : $0 }
        #expect(solvedSum == bestSum)
        #expect(solved == [true, false, false, true, true, false])
    }

    @Test("BloomFilter64 has zero false negatives and fast subset rejection")
    func bloomFilter64() {
        var ancestor = BloomFilter64()
        ancestor.insert("article", namespace: 1, asciiLowercased: true)
        ancestor.insert("card", namespace: 2)
        ancestor.insert("main", namespace: 3)

        var queryHit = BloomFilter64()
        queryHit.insert("ARTICLE", namespace: 1, asciiLowercased: true)
        queryHit.insert("card", namespace: 2)
        #expect(ancestor.mightContainAll(queryHit))

        var queryMiss = BloomFilter64()
        queryMiss.insert("footer", namespace: 1, asciiLowercased: true)
        queryMiss.insert("sidebar", namespace: 2)
        queryMiss.insert("modal", namespace: 2)
        #expect(!ancestor.mightContainAll(queryMiss))
    }

    @Test("FormalConceptLattice enumerates exact maximal bicliques in lectic order")
    func formalConceptLattice() {
        // 4 objects x 4 attributes:
        // obj 0: {0, 1, 2}
        // obj 1: {0, 1, 3}
        // obj 2: {0, 2, 3}
        // obj 3: {1, 2}
        let matrix = [
            [0, 1, 2],
            [0, 1, 3],
            [0, 2, 3],
            [1, 2]
        ]
        let concepts = FormalConceptLattice.enumerateConcepts(
            objectAttributes: matrix,
            attributeCount: 4,
            minExtent: 2,
            minIntent: 1
        )
        // Must contain ({0,1}, {0,1}), ({0,2}, {0,2}), ({0,3}, {1,2}), ({1,2}, {0,3}), ({0,1,2}, {0}), ({0,1,3}, {1}), ({0,2,3}, {2}).
        let expected: Set<FormalConceptLattice.Concept> = [
            .init(extent: [0, 1], intent: [0, 1]),
            .init(extent: [0, 2], intent: [0, 2]),
            .init(extent: [0, 3], intent: [1, 2]),
            .init(extent: [1, 2], intent: [0, 3]),
            .init(extent: [0, 1, 2], intent: [0]),
            .init(extent: [0, 1, 3], intent: [1]),
            .init(extent: [0, 2, 3], intent: [2])
        ]
        #expect(Set(concepts) == expected)
        #expect(concepts.count == expected.count)
    }

    @Test("ByteSink SIMD HTML text and attribute escaping matches exact output")
    func byteSinkEscaping() {
        var textSink = ByteSink()
        textSink.appendEscapedHTMLText("Hello <world> & \"friends\" 'ok'\nline2")
        let textOut = String(decoding: textSink.finish(), as: UTF8.self)
        #expect(textOut == "Hello &lt;world&gt; &amp; \"friends\" 'ok'\nline2")

        var attrSink = ByteSink()
        attrSink.appendEscapedHTMLAttribute("a&b<c>d\"e'f\t")
        let attrOut = String(decoding: attrSink.finish(), as: UTF8.self)
        #expect(attrOut == "a&amp;b&lt;c&gt;d&quot;e&#39;f\t")
    }
}
