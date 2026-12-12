/// Formal Concept Analysis (Ganter & Wille 1999; Ganter's *NextClosure* 1984) over binary
/// object–attribute incidence matrices, supporting bounded concept enumeration and weighted
/// maximum-gain biclique selection (Bosch, Genevès & Layaïda, WWW 2014).
///
/// A *formal concept* `(extent, intent)` is a maximal biclique in the incidence graph:
/// - `extent` is the sorted list of objects possessing every attribute in `intent`, and
/// - `intent` is the sorted list of attributes shared by every object in `extent`.
public enum FormalConceptLattice {
    /// A single maximal biclique `(extent, intent)` in the formal context.
    public struct Concept: Sendable, Hashable {
        public let extent: [Int]
        public let intent: [Int]

        public init(extent: [Int], intent: [Int]) {
            self.extent = extent
            self.intent = intent
        }
    }

    /// Enumerates formal concepts `(extent, intent)` in lectic order via Ganter's NextClosure
    /// algorithm, filtered to concepts with `extent.count >= minExtent` and `intent.count >= minIntent`.
    ///
    /// - Parameters:
    ///   - objectAttributes: For each object `0 ..< objectCount`, the list of attribute IDs in `0 ..< attributeCount`.
    ///   - attributeCount: Total number of distinct attributes `|M|`.
    ///   - minExtent: Minimum number of objects in a concept (default `2`).
    ///   - minIntent: Minimum number of attributes in a concept (default `1`).
    ///   - maxConcepts: Upper bound on visited concepts to keep worst-case exponential lattices bounded.
    /// - Returns: Formal concepts `(extent, intent)` in lectic order meeting the support thresholds.
    public static func enumerateConcepts(
        objectAttributes: [[Int]],
        attributeCount: Int,
        minExtent: Int = 2,
        minIntent: Int = 1,
        maxConcepts: Int = 512
    ) -> [Concept] {
        guard
            let context = LatticeContext(
                objectAttributes: objectAttributes,
                attributeCount: attributeCount,
                minExtent: minExtent,
                minIntent: minIntent
            ),
            maxConcepts > 0
        else {
            return []
        }

        var results: [Concept] = []
        var visited = 0

        var current = context.closeIntent([Bool](repeating: false, count: context.attrCount))
        if let first = context.materialize(extent: current.extent, compactIntent: current.intent) {
            results.append(first)
        }
        visited += 1

        while visited < maxConcepts, let next = context.nextClosure(after: current.intent) {
            current = next
            visited += 1
            if let concept = context.materialize(extent: current.extent, compactIntent: current.intent) {
                results.append(concept)
            }
        }
        return results
    }

    private struct LatticeContext {
        let orderedAttrs: [Int]
        let activeExtents: [RoaringBitmap]
        let allObjects: RoaringBitmap
        let minExtent: Int
        let minIntent: Int
        var attrCount: Int { orderedAttrs.count }

        init?(objectAttributes: [[Int]], attributeCount: Int, minExtent: Int, minIntent: Int) {
            let objCount = objectAttributes.count
            guard objCount >= minExtent, attributeCount > 0 else { return nil }

            var attrExtent = [RoaringBitmap](repeating: RoaringBitmap(), count: attributeCount)
            for (obj, attrs) in objectAttributes.enumerated() {
                for attr in attrs where attr >= 0 && attr < attributeCount {
                    attrExtent[attr].insert(UInt32(obj))
                }
            }

            let activeAttrs = (0 ..< attributeCount).filter { attrExtent[$0].cardinality >= minExtent }
            guard !activeAttrs.isEmpty else { return nil }

            let ordered = activeAttrs.sorted { a, b in
                let ca = attrExtent[a].cardinality
                let cb = attrExtent[b].cardinality
                return ca != cb ? ca > cb : a < b
            }
            var extents: [RoaringBitmap] = []
            extents.reserveCapacity(ordered.count)
            for attr in ordered { extents.append(attrExtent[attr]) }

            var universe = RoaringBitmap()
            for obj in 0 ..< objCount { universe.insert(UInt32(obj)) }

            self.orderedAttrs = ordered
            self.activeExtents = extents
            self.allObjects = universe
            self.minExtent = minExtent
            self.minIntent = minIntent
        }

        func closeIntent(_ seed: [Bool]) -> (extent: RoaringBitmap, intent: [Bool]) {
            var ext = allObjects
            var initialized = false
            for idx in 0 ..< attrCount where seed[idx] {
                ext = initialized ? ext.intersection(activeExtents[idx]) : activeExtents[idx]
                initialized = true
                if ext.isEmpty { break }
            }
            var closed = [Bool](repeating: false, count: attrCount)
            if ext.isEmpty {
                for idx in 0 ..< attrCount { closed[idx] = true }
                return (ext, closed)
            }
            for idx in 0 ..< attrCount where ext.isSubset(of: activeExtents[idx]) {
                closed[idx] = true
            }
            return (ext, closed)
        }

        func nextClosure(after intent: [Bool]) -> (extent: RoaringBitmap, intent: [Bool])? {
            for i in stride(from: attrCount - 1, through: 0, by: -1) where !intent[i] {
                var candidate = [Bool](repeating: false, count: attrCount)
                for j in 0 ..< i { candidate[j] = intent[j] }
                candidate[i] = true

                let closed = closeIntent(candidate)
                var lectic = true
                for j in 0 ..< i where closed.intent[j] && !intent[j] {
                    lectic = false
                    break
                }
                if lectic { return closed }
            }
            return nil
        }

        func materialize(extent: RoaringBitmap, compactIntent: [Bool]) -> Concept? {
            guard extent.cardinality >= minExtent else { return nil }
            var intent: [Int] = []
            for idx in 0 ..< attrCount where compactIntent[idx] {
                intent.append(orderedAttrs[idx])
            }
            guard intent.count >= minIntent else { return nil }
            intent.sort()
            var extList: [Int] = []
            extList.reserveCapacity(extent.cardinality)
            extent.forEach { extList.append(Int($0)) }
            return Concept(extent: extList, intent: intent)
        }
    }
}
