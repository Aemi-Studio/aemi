import AemiKernels
import Testing

@Suite("Track R2 SIMD Codecs: UTF-16LE->UTF-8 (simdutf) & Masked VByte Varints")
struct TrackR2CodecsTests {
    @Test func `transcodeUTF16LEToUTF8 matches Swift UTF8 across ASCII, 2-byte BMP, 3-byte CJK, and emoji`() {
        let samples = [
            "",
            "Hello, world! 0123456789 quick brown fox jumps over the lazy dog.",
            "Привет мир! Ελληνικά café naïve résumé",
            "日本語のテキストと漢字テスト🚀🔥👨‍👩‍👧‍👦",
            "mix ASCII + café + 漢字 + 🎉 tail"
        ]
        for sample in samples {
            var leBytes: [UInt8] = []
            for unit in sample.utf16 {
                leBytes.append(UInt8(unit & 0xFF))
                leBytes.append(UInt8(unit >> 8))
            }
            let expected = Array(sample.utf8)
            var out = [UInt8](repeating: 0, count: expected.count + 16)
            let result = leBytes.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    guard let s = src.baseAddress, let d = dst.baseAddress else {
                        return AemiKernels.UTF16TranscodeResult.ok(0)
                    }
                    return AemiKernels.transcodeUTF16LEToUTF8(
                        source: s,
                        unitCount: leBytes.count / 2,
                        into: d,
                        capacity: dst.count
                    )
                }
            }
            #expect(result == .ok(expected.count))
            #expect(Array(out.prefix(expected.count)) == expected)
        }
    }

    @Test func `transcodeUTF16LEToUTF8 rejects lone surrogates and reports small buffer`() {
        // Lone high surrogate 0xD800
        let loneHigh: [UInt8] = [0x00, 0xD8]
        var dst = [UInt8](repeating: 0, count: 8)
        let r1 = loneHigh.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                AemiKernels.transcodeUTF16LEToUTF8(
                    source: s.baseAddress!,
                    unitCount: 1,
                    into: d.baseAddress!,
                    capacity: d.count
                )
            }
        }
        #expect(r1 == .invalidSurrogate)

        // Buffer too small
        let ascii: [UInt8] = Array("0123456789ABCDEF".utf8).flatMap { [$0, 0] }
        var tiny = [UInt8](repeating: 0, count: 4)
        let r2 = ascii.withUnsafeBufferPointer { s in
            tiny.withUnsafeMutableBufferPointer { d in
                AemiKernels.transcodeUTF16LEToUTF8(
                    source: s.baseAddress!,
                    unitCount: 16,
                    into: d.baseAddress!,
                    capacity: d.count
                )
            }
        }
        #expect(r2 == .bufferTooSmall)
    }

    @Test func `decodeVarintsUInt32 round-trips 1-to-5 byte LEB128 batches identically`() throws {
        var values: [UInt32] = Array(0 ..< 64)
        values.append(contentsOf: [127, 128, 300, 16_383, 16_384, 2_097_151, 268_435_455, UInt32.max])
        values.append(contentsOf: (0 ..< 32).map { UInt32($0) })  // trailing 1-byte NEON run

        var encoded: [UInt8] = []
        for v in values {
            var x = v
            while x >= 0x80 {
                encoded.append(UInt8((x & 0x7F) | 0x80))
                x >>= 7
            }
            encoded.append(UInt8(x))
        }

        var decoded = [UInt32](repeating: 0, count: values.count)
        let res = encoded.withUnsafeBufferPointer { s in
            decoded.withUnsafeMutableBufferPointer { d in
                AemiKernels.decodeVarintsUInt32(
                    source: s.baseAddress!,
                    count: s.count,
                    into: d.baseAddress!,
                    capacity: d.count
                )
            }
        }
        let unpacked = try #require(res)
        #expect(unpacked.decoded == values.count)
        #expect(unpacked.consumed == encoded.count)
        #expect(decoded == values)
    }
}
