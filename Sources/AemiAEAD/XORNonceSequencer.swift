internal import AemiKernels

/// Errors raised by ``XORNonceSequencer`` when invalid IV length or sequence exhaustion occurs.
public enum XORNonceSequencerError: Error, Sendable, Equatable {
    /// Static IV length was not 12 bytes.
    case invalidIVLength(actual: Int)
    /// Sequence / packet number reached or exceeded the configured cryptographic limit.
    case sequenceLimitReached
}

/// RFC 8446 §5.3 & RFC 9001 §5.3 96-bit XOR nonce derivation (`iv XOR zero_extend(seq)`) paired
/// with a monotonic non-wrapping sequence ceiling and redacted, auto-zeroizing IV storage.
///
/// The static 12-byte IV is held inside an `mlock`-pinned ``SecretBox`` that wipes automatically
/// when released and redacts itself from `String(describing:)`.
/// @fc:proof realizes smt2:aead_counter_length_bounds
public struct XORNonceSequencer: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Exact IV & nonce byte length (96 bits).
    public static let nonceByteCount = 12

    private let ivBox: SecretBox
    /// Maximum number of sequential records allowed before ``nextNonce()`` refuses (`sequence < limit`).
    public let sequenceLimit: UInt64
    /// Proactive rotation lead margin (`needsRotation` becomes true at `sequence >= sequenceLimit - rotationMargin`).
    public let rotationMargin: UInt64
    /// Next sequence number to be issued by ``nextNonce()``.
    public private(set) var sequenceNumber: UInt64 = 0

    /// Redacted textual description (never exposes IV bytes).
    public var description: String {
        "<XORNonceSequencer seq=\(sequenceNumber)/\(sequenceLimit) iv=redacted>"
    }

    /// Redacted debug description (never exposes IV bytes).
    public var debugDescription: String { description }

    /// @fc:proof realizes smt2:rotationThreshold
    /// @fc:spec ensures: result <= limit
    /// @fc:spec ensures: implies(margin <= limit, result + margin == limit)
    /// @fc:spec ensures: implies(margin > limit, result == 0)
    public static func rotationThreshold(limit: UInt64, margin: UInt64) -> UInt64 {
        limit >= margin ? limit - margin : 0
    }

    /// @fc:proof realizes smt2:clampedSequenceLimit
    /// @fc:spec ensures: result < 18446744073709551615
    /// @fc:spec ensures: result <= requested
    public static func clampedSequenceLimit(_ requested: UInt64) -> UInt64 {
        requested < (UInt64.max - 1) ? requested : (UInt64.max - 1)
    }

    /// @fc:proof realizes smt2:isValidIVLength
    /// @fc:spec ensures: implies(result, count == 12)
    /// @fc:spec ensures: implies(count != 12, !result)
    public static func isValidIVLength(_ count: Int) -> Bool {
        count == 12
    }

    /// Whether the sequence counter has entered the proactive key-update window.
    public var needsRotation: Bool {
        let threshold = Self.rotationThreshold(limit: sequenceLimit, margin: rotationMargin)
        return sequenceNumber >= threshold
    }

    /// Creates a sequencer from a 12-byte static IV and cryptographic sequence bounds.
    ///
    /// `sequenceLimit` is capped below `UInt64.max` so `sequenceNumber + 1` can never wrap.
    public init(
        iv: [UInt8],
        sequenceLimit: UInt64 = UInt64.max - 1,
        rotationMargin: UInt64 = 0
    ) throws(XORNonceSequencerError) {
        guard iv.count == Self.nonceByteCount else {
            throw .invalidIVLength(actual: iv.count)
        }
        self.ivBox = SecretBox(copying: iv)
        self.sequenceLimit = min(sequenceLimit, UInt64.max - 1)
        self.rotationMargin = rotationMargin
    }

    /// Takes ownership of a 12-byte static IV, scrubbing and emptying `iv` immediately.
    public init(
        takingIV iv: inout [UInt8],
        sequenceLimit: UInt64 = UInt64.max - 1,
        rotationMargin: UInt64 = 0
    ) throws(XORNonceSequencerError) {
        guard iv.count == Self.nonceByteCount else {
            AemiKernels.secureZero(&iv)
            iv.removeAll(keepingCapacity: false)
            throw .invalidIVLength(actual: iv.count)
        }
        self.ivBox = SecretBox(taking: &iv)
        self.sequenceLimit = min(sequenceLimit, UInt64.max - 1)
        self.rotationMargin = rotationMargin
    }

    /// Derives `iv XOR (0x00000000 || bigEndian64(sequence))` into a caller-supplied 12-byte buffer
    /// (zero heap allocation on hot paths).
    @inline(__always)
    public func deriveNonce(for sequence: UInt64, into out: inout [UInt8]) {
        precondition(out.count == Self.nonceByteCount, "nonce output buffer must be 12 bytes")
        ivBox.withUnsafeBytes { iv in
            out[0] = iv[0]
            out[1] = iv[1]
            out[2] = iv[2]
            out[3] = iv[3]
            out[4] = iv[4] ^ UInt8(truncatingIfNeeded: sequence >> 56)
            out[5] = iv[5] ^ UInt8(truncatingIfNeeded: sequence >> 48)
            out[6] = iv[6] ^ UInt8(truncatingIfNeeded: sequence >> 40)
            out[7] = iv[7] ^ UInt8(truncatingIfNeeded: sequence >> 32)
            out[8] = iv[8] ^ UInt8(truncatingIfNeeded: sequence >> 24)
            out[9] = iv[9] ^ UInt8(truncatingIfNeeded: sequence >> 16)
            out[10] = iv[10] ^ UInt8(truncatingIfNeeded: sequence >> 8)
            out[11] = iv[11] ^ UInt8(truncatingIfNeeded: sequence)
        }
    }

    /// Derives `iv XOR (0x00000000 || bigEndian64(sequence))` and returns a 12-byte array.
    @inline(__always)
    public func deriveNonce(for sequence: UInt64) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.nonceByteCount)
        deriveNonce(for: sequence, into: &out)
        return out
    }

    /// Issues the next monotonic nonce into `out` and increments ``sequenceNumber``, or throws
    /// ``XORNonceSequencerError/sequenceLimitReached`` if `sequenceNumber >= sequenceLimit`.
    @inline(__always)
    public mutating func nextNonce(into out: inout [UInt8]) throws(XORNonceSequencerError) {
        guard sequenceNumber < sequenceLimit else {
            throw .sequenceLimitReached
        }
        deriveNonce(for: sequenceNumber, into: &out)
        sequenceNumber &+= 1
    }

    /// Issues the next monotonic 12-byte nonce and increments ``sequenceNumber``.
    @inline(__always)
    public mutating func nextNonce() throws(XORNonceSequencerError) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.nonceByteCount)
        try nextNonce(into: &out)
        return out
    }
}
