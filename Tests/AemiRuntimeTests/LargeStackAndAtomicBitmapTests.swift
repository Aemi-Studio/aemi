import AemiRuntime
import Testing

@Suite("LargeStack & AtomicBitmap")
struct LargeStackAndAtomicBitmapTests {
    @Test func largeStackRunsDeepRecursion() async {
        @Sendable func sumDown(_ n: Int) -> Int {
            n <= 0 ? 0 : n + sumDown(n - 1)
        }
        let result = await LargeStack.run(stackSize: 16 << 20) { sumDown(4_000) }
        #expect(result == 4_000 * 4_001 / 2)
    }

    @Test func atomicBitmapSingleAndMultiThreaded() async {
        let bitmap = AtomicBitmap(size: 513)
        #expect(bitmap.popCount == 0)
        #expect(bitmap.testAndSet(0))
        #expect(!bitmap.testAndSet(0))
        #expect(bitmap.test(0))
        #expect(bitmap.testAndSet(512))
        #expect(bitmap.allSetBits() == [0, 512])

        let parallel = AtomicBitmap(size: 4_096)
        let winners = await withTaskGroup(of: Int.self) { group in
            for worker in 0 ..< 4 {
                group.addTask {
                    var won = 0
                    for i in 0 ..< 4_096 {
                        let idx = (i + worker * 17) & 4_095
                        if parallel.testAndSet(idx) { won += 1 }
                    }
                    return won
                }
            }
            var total = 0
            for await w in group { total += w }
            return total
        }
        #expect(winners == 4_096)
        #expect(parallel.popCount == 4_096)
    }
}
