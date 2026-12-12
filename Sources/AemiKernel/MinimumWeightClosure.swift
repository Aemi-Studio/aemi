/// Solves Maximum-Weight Closure and Minimum-Weight Closure problems on any directed graph
/// via Picard's (1976) polynomial-time reduction to an `s`–`t` minimum cut, solved with Dinic's
/// blocking-flow algorithm (`O(V^2 E)` worst case, near-linear on sparse DAGs).
///
/// A subset `S` of nodes is *closed* under `dependencies` iff whenever `u` is in `S` and `u -> v`
/// is an edge in `dependencies`, `v` is also in `S`.
public enum MinimumWeightClosure {
    private static let infiniteCapacity = Int.max / 4

    /// Finds a closed subset `S` of `0 ..< weights.count` maximizing `sum(weights[i] for i in S)`.
    ///
    /// - Parameters:
    ///   - weights: Signed benefit of including each node `i` in `S` (`> 0` prefers inclusion, `< 0` prefers exclusion).
    ///   - dependencies: Directed implication graph where edge `u -> v` means `u in S => v in S`.
    /// - Returns: Boolean mask of length `weights.count` where `result[i]` is `true` iff node `i` is in `S`.
    public static func maximumWeightClosure(
        weights: [Int],
        dependencies: some Digraph
    ) -> [Bool] {
        let n = weights.count
        precondition(dependencies.nodeCount == n, "dependencies.nodeCount must match weights.count")
        guard n > 0 else { return [] }

        let source = n
        let sink = n + 1
        var flow = DinicNetwork(nodeCount: n + 2, source: source, sink: sink)

        for i in 0 ..< n {
            let w = weights[i]
            if w > 0 {
                flow.addEdge(source, i, w)
            } else if w < 0 {
                let absW = w == Int.min ? infiniteCapacity : -w
                flow.addEdge(i, sink, min(absW, infiniteCapacity))
            }
            let deg = dependencies.successorCount(of: i)
            for pos in 0 ..< deg {
                let target = dependencies.successor(of: i, at: pos)
                if target >= 0 && target < n && target != i {
                    flow.addEdge(i, target, infiniteCapacity)
                }
            }
        }

        flow.runMaxFlow(infiniteCapacity: infiniteCapacity)
        return flow.sourceSideMask(prefixCount: n)
    }

    /// Finds a closed subset `S` of `0 ..< costs.count` minimizing `sum(costs[i] for i in S)`.
    public static func minimumWeightClosure(
        costs: [Int],
        dependencies: some Digraph
    ) -> [Bool] {
        let negated = costs.map { c in c == Int.min ? infiniteCapacity : -c }
        return maximumWeightClosure(weights: negated, dependencies: dependencies)
    }

    private struct DinicNetwork {
        struct Edge {
            var to: Int
            var rev: Int
            var cap: Int
        }

        let nodeCount: Int
        let source: Int
        let sink: Int
        var adj: [[Edge]]
        var level: [Int]
        var iter: [Int]
        var queue: [Int]

        init(nodeCount: Int, source: Int, sink: Int) {
            self.nodeCount = nodeCount
            self.source = source
            self.sink = sink
            self.adj = [[Edge]](repeating: [], count: nodeCount)
            self.level = [Int](repeating: -1, count: nodeCount)
            self.iter = [Int](repeating: 0, count: nodeCount)
            self.queue = [Int](repeating: 0, count: nodeCount)
        }

        mutating func addEdge(_ u: Int, _ v: Int, _ cap: Int) {
            let fwdIdx = adj[u].count
            let revIdx = adj[v].count
            adj[u].append(Edge(to: v, rev: revIdx, cap: cap))
            adj[v].append(Edge(to: u, rev: fwdIdx, cap: 0))
        }

        mutating func runMaxFlow(infiniteCapacity: Int) {
            while buildLevelGraph() {
                for i in 0 ..< nodeCount { iter[i] = 0 }
                while dfs(source, infiniteCapacity) > 0 {}
            }
        }

        private mutating func buildLevelGraph() -> Bool {
            for i in 0 ..< nodeCount { level[i] = -1 }
            level[source] = 0
            var head = 0
            var tail = 0
            queue[tail] = source
            tail += 1
            while head < tail {
                let u = queue[head]
                head += 1
                let nextLevel = level[u] + 1
                for edge in adj[u] where edge.cap > 0 && level[edge.to] == -1 {
                    level[edge.to] = nextLevel
                    queue[tail] = edge.to
                    tail += 1
                }
            }
            return level[sink] != -1
        }

        private mutating func dfs(_ u: Int, _ pushed: Int) -> Int {
            if u == sink || pushed == 0 { return pushed }
            while iter[u] < adj[u].count {
                let ei = iter[u]
                let edge = adj[u][ei]
                if edge.cap > 0 && level[edge.to] == level[u] + 1 {
                    let tr = dfs(edge.to, min(pushed, edge.cap))
                    if tr > 0 {
                        adj[u][ei].cap -= tr
                        adj[edge.to][edge.rev].cap += tr
                        return tr
                    }
                }
                iter[u] += 1
            }
            return 0
        }

        mutating func sourceSideMask(prefixCount: Int) -> [Bool] {
            var reachable = [Bool](repeating: false, count: nodeCount)
            var head = 0
            var tail = 0
            reachable[source] = true
            queue[tail] = source
            tail += 1
            while head < tail {
                let u = queue[head]
                head += 1
                for edge in adj[u] where edge.cap > 0 && !reachable[edge.to] {
                    reachable[edge.to] = true
                    queue[tail] = edge.to
                    tail += 1
                }
            }
            return Array(reachable[0 ..< prefixCount])
        }
    }
}
