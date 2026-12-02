/// Cache-oblivious 1-indexed BFS (Eytzinger) static search table (Khuong & Morin, ACM JEA 2017).
///
/// Stores a sorted array of `N` elements in breadth-first binary-tree order (`left = 2 * i`,
/// `right = 2 * i + 1`, with a unused sentinel at index 0). The top 4–6 tree levels stay L1-resident
/// and search proceeds with branchless index updates, outperforming standard sorted-array binary
/// search by 2×–4× on large read-only tables (Unicode ranges, IDNA tables, HTML entities) with zero
/// extra memory overhead.
public struct EytzingerTable<Element: Comparable & Sendable>: Sendable {
    /// 1-indexed BFS array of length `count + 1` (slot 0 is unused padding; elements live in `1...count`).
    private let tree: ContiguousArray<Element>

    /// Number of elements in the table.
    public var count: Int { Swift.max(0, tree.count - 1) }

    /// Whether the table holds no elements.
    public var isEmpty: Bool { count == 0 }

    /// Builds an Eytzinger table from an arbitrary collection (sorted deterministically on construction).
    public init<S: Sequence>(_ elements: S) where S.Element == Element {
        self.init(sorted: elements.sorted())
    }

    /// Builds an Eytzinger table from an already-sorted array in $O(N)$ linear time (iterative in-order fill).
    public init(sorted: [Element]) {
        let n = sorted.count
        guard n > 0 else {
            self.tree = []
            return
        }
        var storage = ContiguousArray<Element>(repeating: sorted[0], count: n + 1)
        // Iterative in-order traversal of implicit 1-indexed complete binary tree `1...n`.
        var stack: [Int] = []
        stack.reserveCapacity(64)
        var node = 1
        var src = 0
        while node <= n || !stack.isEmpty {
            while node <= n {
                stack.append(node)
                node <<= 1
            }
            let cur = stack.removeLast()
            storage[cur] = sorted[src]
            src += 1
            node = (cur << 1) | 1
        }
        self.tree = storage
    }

    /// Returns the smallest element `>= target`, or `nil` if all elements are `< target`.
    @inline(__always)
    public func lowerBound(of target: Element) -> Element? {
        let n = count
        guard n > 0 else { return nil }
        var k = 1
        while k <= n {
            // Branchless ternary compiles to `cinc` / `cmov` on ARM64 / x86-64.
            k = (k &<< 1) &+ (tree[k] < target ? 1 : 0)
        }
        // Restore the last node where we branched left (`tree[node] >= target`):
        // strip trailing 1-bits (`(~k).trailingZeroBitCount`) plus the final left-step bit.
        let shift = (~k).trailingZeroBitCount &+ 1
        let idx = k &>> shift
        return idx > 0 ? tree[idx] : nil
    }

    /// Returns `true` iff `target` is present in the table.
    @inline(__always)
    public func contains(_ target: Element) -> Bool {
        guard let hit = lowerBound(of: target) else { return false }
        return hit == target
    }
}
