/// Cache-oblivious 1-indexed BFS (Eytzinger) static search table (Khuong & Morin, ACM JEA 2017).
///
/// Stores a sorted array of `N` elements in breadth-first binary-tree order (`left = 2 * i`,
/// `right = 2 * i + 1`, with an unused sentinel at index 0). Marked `@inlinable` so cross-module
/// callers specialize `<` without generic witness-table dispatch and execute branchless `cinc`/`cmov`
/// steps directly on the contiguous buffer.
public struct EytzingerTable<Element: Comparable & Sendable>: Sendable {
    /// 1-indexed BFS array of length `count + 1` (slot 0 is unused padding; elements live in `1...count`).
    @usableFromInline
    let tree: ContiguousArray<Element>

    /// Number of elements in the table.
    @inlinable
    public var count: Int { Swift.max(0, tree.count - 1) }

    /// Whether the table holds no elements.
    @inlinable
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
    @inlinable
    @inline(__always)
    public func lowerBound(of target: Element) -> Element? {
        let n = tree.count &- 1
        guard n > 0 else { return nil }
        return tree.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            var k = 1
            while k <= n {
                k = (k &<< 1) &+ (unsafe base[k] < target ? 1 : 0)
            }
            let shift = (~k).trailingZeroBitCount &+ 1
            let idx = k &>> shift
            return idx > 0 ? unsafe base[idx] : nil
        }
    }

    /// Returns `true` iff `target` is present in the table.
    @inlinable
    @inline(__always)
    public func contains(_ target: Element) -> Bool {
        guard let hit = lowerBound(of: target) else { return false }
        return hit == target
    }
}
