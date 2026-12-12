internal import CAemiKernels

extension AemiKernels {
    /// Result of transcoding UTF-16LE code units into UTF-8 bytes via `CAemiKernels/aemi_utf16.c`
    /// (`simdutf`-style NEON/SSE2 ASCII & 2-byte BMP fast paths + strict surrogate validation).
    public enum UTF16TranscodeResult: Equatable, Sendable {
        /// Valid UTF-16LE transcoded cleanly; carries UTF-8 byte count written.
        case ok(Int)
        /// Encountered a lone high or low surrogate.
        case invalidSurrogate
        /// Destination buffer had insufficient capacity.
        case bufferTooSmall
    }

    /// Transcodes `unitCount` UTF-16LE code units (2 * `unitCount` bytes) at `src` into `dst`.
    @inline(__always)
    public static func transcodeUTF16LEToUTF8(
        source src: UnsafePointer<UInt8>,
        unitCount: Int,
        into dst: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> UTF16TranscodeResult {
        guard unitCount > 0 else { return .ok(0) }
        let res = unsafe aemi_utf16le_to_utf8(src, unitCount, dst, capacity)
        if res >= 0 { return .ok(Int(res)) }
        return res == -2 ? .bufferTooSmall : .invalidSurrogate
    }

    /// Decodes consecutive LEB128 `UInt32` varints (Protobuf wire format) from `src[0..<srcCount]`
    /// into `dst[0..<capacity]` using Masked-VByte-style SIMD batch decoding (`aemi_varint_decode_u32`).
    /// Returns `(decodedCount, bytesConsumed)` or `nil` on truncated/overflowing varint.
    @inline(__always)
    public static func decodeVarintsUInt32(
        source src: UnsafePointer<UInt8>,
        count srcCount: Int,
        into dst: UnsafeMutablePointer<UInt32>,
        capacity: Int
    ) -> (decoded: Int, consumed: Int)? {
        guard srcCount > 0, capacity > 0 else { return (0, 0) }
        var consumed: Int = 0
        let decoded = unsafe aemi_varint_decode_u32(src, srcCount, dst, capacity, &consumed)
        guard decoded >= 0 else { return nil }
        return (Int(decoded), consumed)
    }
}
