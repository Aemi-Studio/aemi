import AemiKernels
import Testing

/// The whole-buffer digests over the raw update kernels: known vectors, the empty case, and agreement with the update
/// kernels across lengths that cross every vector width.
struct AemiKernelsDigestsTests {
    @Test func knownVectors() {
        #expect(AemiKernels.crc32IEEE(of: []) == 0)
        #expect(AemiKernels.crc32IEEE(of: Array("123456789".utf8)) == 0xCBF4_3926)
        #expect(AemiKernels.adler32(of: []) == 1)
        #expect(AemiKernels.adler32(of: Array("Wikipedia".utf8)) == 0x11E6_0398)
    }

    @Test func agreesWithTheUpdateKernels() {
        let data = (0 ..< 4099).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 7) }
        for length in [1, 15, 16, 17, 63, 64, 65, 255, 4096, 4099] {
            let bytes = Array(data[0 ..< length])
            let (crc, adler) = bytes.withUnsafeBufferPointer { buffer in
                let base = buffer.baseAddress!
                return (
                    ~AemiKernels.crc32IEEE(0xFFFF_FFFF, base, count: length, backend: .scalar),
                    AemiKernels.adler32Update(1, base: base, count: length, backend: .scalar)
                )
            }
            #expect(AemiKernels.crc32IEEE(of: bytes) == crc, "crc length=\(length)")
            #expect(AemiKernels.adler32(of: bytes) == adler, "adler length=\(length)")
        }
    }
}
