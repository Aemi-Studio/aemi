/// Single-register 64-bit Bloom filter for O(1) ancestor/membership fast rejection
/// (Stylo / Servo ancestor filter design, Anderson et al. 2016).
///
/// Inserting a key sets two independent bit positions derived from a SplitMix64-mixed hash.
/// Testing whether all keys in `query` might be present in `self` is a single bitwise AND:
/// `(self.bits & query.bits) == query.bits`.
public struct BloomFilter64: Sendable, Hashable {
    public var bits: UInt64

    @inlinable
    public init(bits: UInt64 = 0) {
        self.bits = bits
    }

    @inlinable public var isEmpty: Bool { bits == 0 }

    /// Computes a well-avalanched 2-bit mask for a 64-bit hash.
    @inlinable
    public static func mask(forHash hash: UInt64) -> UInt64 {
        var z = hash &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z &>> 31
        let b1 = z & 63
        let b2 = (z &>> 6) & 63
        return (1 &<< b1) | (1 &<< b2)
    }

    /// Computes a deterministic 64-bit hash for a UTF-8 byte sequence, optionally ASCII-lowercased.
    @inlinable
    public static func hashUTF8(_ string: String, asciiLowercased: Bool = false) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in string.utf8 {
            let b: UInt8 =
                asciiLowercased && byte >= 65 && byte <= 90 ? (byte &+ 32) : byte
            h ^= UInt64(b)
            h &*= 0x0000_0100_0000_01B3
        }
        return h
    }

    /// Computes a deterministic tagged hash so different namespaces (e.g. tag vs. class vs. id)
    /// do not collide trivially even when their raw text is identical.
    @inlinable
    public static func hashTagged(_ tag: UInt8, _ string: String, asciiLowercased: Bool = false) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325 ^ UInt64(tag)
        h &*= 0x0000_0100_0000_01B3
        for byte in string.utf8 {
            let b: UInt8 =
                asciiLowercased && byte >= 65 && byte <= 90 ? (byte &+ 32) : byte
            h ^= UInt64(b)
            h &*= 0x0000_0100_0000_01B3
        }
        return h
    }

    @inlinable
    public mutating func insert(hash: UInt64) {
        bits |= Self.mask(forHash: hash)
    }

    @inlinable
    public mutating func insert(_ string: String, namespace: UInt8 = 0, asciiLowercased: Bool = false) {
        bits |= Self.mask(forHash: Self.hashTagged(namespace, string, asciiLowercased: asciiLowercased))
    }

    @inlinable
    public func mightContain(hash: UInt64) -> Bool {
        let m = Self.mask(forHash: hash)
        return (bits & m) == m
    }

    @inlinable
    public func mightContain(_ string: String, namespace: UInt8 = 0, asciiLowercased: Bool = false) -> Bool {
        mightContain(hash: Self.hashTagged(namespace, string, asciiLowercased: asciiLowercased))
    }

    /// True iff every bit set in `required` is also set in `self` (O(1) subset test).
    @inlinable
    public func mightContainAll(_ required: Self) -> Bool {
        (bits & required.bits) == required.bits
    }

    @inlinable
    public func union(_ other: Self) -> Self {
        Self(bits: bits | other.bits)
    }

    @inlinable
    public mutating func formUnion(_ other: Self) {
        bits |= other.bits
    }
}
