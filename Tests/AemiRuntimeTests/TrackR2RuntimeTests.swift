import AemiRuntime
import Testing

@Suite("Track R2 Runtime: CoDel AQM (RFC 8289) & PCT Concurrency Scheduler (ASPLOS 2010)")
struct TrackR2RuntimeTests {
    @Test func `CoDel absorbs short bursts and drops only under sustained standing queue delay`() {
        var codel = CoDelController(target: .milliseconds(5), interval: .milliseconds(100))
        // Short 40ms burst above 5ms target must NOT trigger drops.
        let d0 = codel.shouldDrop(sojourn: .milliseconds(20), at: .milliseconds(0))
        let d1 = codel.shouldDrop(sojourn: .milliseconds(20), at: .milliseconds(40))
        let d2 = codel.shouldDrop(sojourn: .milliseconds(2), at: .milliseconds(50))
        #expect(!d0 && !d1 && !d2)

        // Sustained delay >= 100ms enters dropping state!
        let d3 = codel.shouldDrop(sojourn: .milliseconds(15), at: .milliseconds(100))
        let d4 = codel.shouldDrop(sojourn: .milliseconds(15), at: .milliseconds(205))
        #expect(!d3 && d4 && codel.isDropping)
        // Recovers immediately once sojourn drops below target.
        let d5 = codel.shouldDrop(sojourn: .milliseconds(2), at: .milliseconds(250))
        #expect(!d5 && !codel.isDropping)
    }

    @Test func `PCTScheduler deterministically discovers depth-2 concurrency preemption from fixed seeds`() {
        var hitDepth2Preemption = false
        for seed in UInt64(1) ... 32 {
            var sched = PCTScheduler(taskCount: 2, totalSteps: 4, bugDepth: 2, seed: seed)
            var pc = [0, 0]
            var trace: [Int] = []
            while true {
                let enabled = [0, 1].filter { pc[$0] < 2 }
                guard let next = sched.nextTask(from: enabled) else { break }
                trace.append(next)
                pc[next] += 1
            }
            // Depth-2 preemption: first task starts, gets preempted by second task running to completion, then resumes.
            if trace == [0, 1, 1, 0] || trace == [1, 0, 0, 1] {
                hitDepth2Preemption = true
                break
            }
        }
        #expect(hitDepth2Preemption)
    }
}
