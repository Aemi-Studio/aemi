import AemiKernel
import Testing

@Suite("Eytzinger cache-oblivious binary search")
struct EytzingerTableTests {
    @Test func `matches sorted lowerBound and contains exhaustively across sizes`() {
        for n in [0, 1, 2, 3, 7, 8, 15, 16, 17, 63, 64, 100, 1023, 1024] {
            let sorted = (0 ..< n).map { $0 * 3 + 1 }
            let table = EytzingerTable(sorted: sorted)
            #expect(table.count == n)
            for query in 0 ..< (n * 3 + 5) {
                let expected = sorted.first { $0 >= query }
                #expect(table.lowerBound(of: query) == expected, "n=\(n) query=\(query)")
                #expect(table.contains(query) == (expected == query))
            }
        }
    }
}
