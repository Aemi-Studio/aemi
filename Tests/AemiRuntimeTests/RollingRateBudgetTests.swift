import AemiRuntime
import Testing

@Suite("AemiRuntime RollingRateBudget")
struct RollingRateBudgetTests {
    @Test func `RollingRateBudget enforces cap within window and decays on rollover`() {
        var budget = RollingRateBudget(limit: 3, interval: 1_000_000_000, start: 100)
        let c1 = budget.charge(at: 100)
        let c2 = budget.charge(at: 500)
        let c3 = budget.charge(at: 999_999_999)
        let c4 = budget.charge(at: 999_999_999)
        #expect(c1)
        #expect(c2)
        #expect(c3)
        #expect(!c4)
        #expect(budget.count == 4)

        // Window rolls over at start + interval = 1_000_000_100 -> resets count!
        let c5 = budget.charge(at: 1_000_000_100)
        #expect(c5)
        #expect(budget.count == 1)
    }

    @Test func `RollingRateBudget saturates without signed overflow on extreme amounts`() {
        var budget = RollingRateBudget(limit: 10, interval: 100, start: 0)
        let r1 = budget.charge(Int.max, at: 10)
        let r2 = budget.charge(1, at: 20)
        #expect(!r1)
        #expect(!r2)
        #expect(budget.count == Int.max)
    }
}
