//
//  PCTScheduler.swift
//  AemiRuntime
//
//  Probabilistic Concurrency Testing (Sebastian Burckhardt, Pravesh Kothari, Madanlal Musuvathi &
//  Santosh Nagarakatte, ASPLOS 2010: "A Randomized Scheduler with Probabilistic Guarantees of
//  Finding Bugs").
//
//  For `n` cooperative tasks, `k` total scheduling steps, and bug depth `d`, PCT assigns random
//  initial priorities and picks `d - 1` random priority-lowering points, guaranteeing every depth-`d`
//  concurrency bug is hit with probability >= 1 / (n * k^(d - 1)) — reproducible from one UInt64 seed!
//

internal import AemiKernel

/// Deterministic single-seed PCT randomized priority scheduler (Burckhardt et al., ASPLOS 2010)
/// for systematic concurrency & interleaving testing.
public struct PCTScheduler: Sendable {
    public let taskCount: Int
    public let bugDepth: Int
    private var priorities: [Int]
    private var changePoints: [Int]
    private var nextChangeIdx = 0
    private var stepCount = 0

    /// Initializes a deterministic PCT schedule for `taskCount` tasks, estimated `totalSteps`, and target `bugDepth` (`d >= 1`).
    public init(taskCount: Int, totalSteps: Int, bugDepth: Int = 2, seed: UInt64) {
        let n = Swift.max(1, taskCount)
        let d = Swift.max(1, Swift.min(bugDepth, n))
        let k = Swift.max(1, totalSteps)
        self.taskCount = n
        self.bugDepth = d

        var rng = SplitMix64(seed: seed)
        // Assign a random permutation of initial priorities in `d ..< (d + n)`.
        var order = Array(0 ..< n)
        for i in stride(from: n - 1, through: 1, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            order.swapAt(i, j)
        }
        var prio = [Int](repeating: 0, count: n)
        for (rank, task) in order.enumerated() {
            prio[task] = d + rank
        }
        self.priorities = prio

        // Pick `d - 1` sorted priority-lowering step indices in `0 ..< k`.
        var points: [Int] = []
        if d > 1 {
            points.reserveCapacity(d - 1)
            for _ in 0 ..< (d - 1) {
                points.append(Int(rng.next() % UInt64(k)))
            }
            points.sort()
        }
        self.changePoints = points
    }

    /// Selects the highest-priority enabled task from `enabledTasks`, advancing the PCT step counter
    /// and applying any priority-lowering change point reached at this step.
    public mutating func nextTask(from enabledTasks: [Int]) -> Int? {
        guard !enabledTasks.isEmpty else { return nil }
        var best = enabledTasks[0]
        var bestPrio = priorities[best]
        for task in enabledTasks.dropFirst() {
            let p = priorities[task]
            if p > bestPrio {
                bestPrio = p
                best = task
            }
        }
        // If this step hits a PCT priority-change point, drop `best` to a unique low priority in `1 ..< d`.
        while nextChangeIdx < changePoints.count, changePoints[nextChangeIdx] <= stepCount {
            priorities[best] = nextChangeIdx + 1
            nextChangeIdx += 1
        }
        stepCount += 1
        return best
    }
}
