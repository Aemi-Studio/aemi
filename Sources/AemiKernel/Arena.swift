/// Growable inline-pointer storage for tight append loops where `Array` CoW uniqueness checks dominate.
///
/// Copies share the underlying block; callers append through one owner while building and treat finished copies as
/// read-only. Growth allocates a fresh block and leaves the old block valid for any existing copy up to its own count.
@safe
public struct Arena<Element: BitwiseCopyable>: @unchecked Sendable {
    @safe private final class Block: @unchecked Sendable {
        let pointer: UnsafeMutablePointer<Element>

        init(capacity: Int) {
            unsafe pointer = UnsafeMutablePointer<Element>.allocate(capacity: capacity)
        }

        deinit {
            unsafe pointer.deallocate()
        }
    }

    private var block: Block
    // SAFETY: `block.pointer`, valid for `capacity` elements while `block` lives.
    private var base: UnsafeMutablePointer<Element>
    public private(set) var count = 0
    private var capacity: Int

    public init(capacity: Int = 16) {
        self.capacity = Swift.max(capacity, 16)
        block = Block(capacity: self.capacity)
        unsafe base = block.pointer
    }

    public var isEmpty: Bool { count == 0 }

    public subscript(index: Int) -> Element {
        @inline(__always) get {
            precondition(UInt(bitPattern: index) < UInt(bitPattern: count), "arena index out of range")
            return unsafe base[index]
        }
        @inline(__always) nonmutating set {
            precondition(UInt(bitPattern: index) < UInt(bitPattern: count), "arena index out of range")
            unsafe base[index] = newValue
        }
    }

    @inline(__always) public var last: Element? { count == 0 ? nil : unsafe base[count - 1] }

    @inline(__always) public mutating func append(_ element: Element) {
        if count == capacity { grow(to: capacity * 2) }
        unsafe (base + count).initialize(to: element)
        count += 1
    }

    /// Drops the last `n` elements.
    public mutating func removeLast(_ n: Int = 1) {
        precondition(n >= 0 && n <= count, "arena removeLast beyond its count")
        count -= n
    }

    /// Cuts the arena back to its first `length` elements.
    public mutating func truncate(to length: Int) {
        precondition(length >= 0 && length <= count, "arena truncate beyond its count")
        count = length
    }

    public mutating func removeAll() { count = 0 }

    public mutating func reserveCapacity(_ minimum: Int) {
        if minimum > capacity { grow(to: minimum) }
    }

    /// Borrows the initialized elements as a mutable buffer for bulk reads or writes.
    @inline(__always)
    public func withUnsafeMutableBufferPointer<R>(
        _ body: (UnsafeMutableBufferPointer<Element>) -> R
    ) -> R {
        unsafe body(UnsafeMutableBufferPointer(start: base, count: count))
    }

    /// Appends `source`, which must not overlap this arena's backing block.
    @inline(__always)
    public mutating func append(contentsOf source: UnsafeBufferPointer<Element>) {
        let length = source.count
        guard length > 0, let from = source.baseAddress else { return }
        if count + length > capacity { grow(to: Swift.max(capacity * 2, count + length)) }
        unsafe (base + count).initialize(from: from, count: length)
        count += length
    }

    public mutating func append(contentsOf elements: [Element]) {
        elements.withUnsafeBufferPointer { unsafe append(contentsOf: $0) }
    }

    public mutating func append(contentsOf elements: ArraySlice<Element>) {
        elements.withUnsafeBufferPointer { unsafe append(contentsOf: $0) }
    }

    private mutating func grow(to newCapacity: Int) {
        let fresh = Block(capacity: newCapacity)
        unsafe fresh.pointer.initialize(from: base, count: count)
        block = fresh
        unsafe base = fresh.pointer
        capacity = newCapacity
    }
}

extension Arena where Element == UInt8 {
    public mutating func append(_ literal: StaticString) {
        unsafe append(contentsOf: UnsafeBufferPointer(start: literal.utf8Start, count: literal.utf8CodeUnitCount))
    }

    public mutating func append(_ string: String) {
        var string = string
        string.withUTF8 { unsafe append(contentsOf: $0) }
    }

    public func bytes(from start: Int) -> [UInt8] {
        precondition(start >= 0 && start <= count, "arena index out of range")
        return unsafe Array(UnsafeBufferPointer(start: base + start, count: count - start))
    }

    public var array: [UInt8] { bytes(from: 0) }
}
