import AemiColor
import AemiKernel
import AemiKernels
import AemiTestKit
import Testing

@Suite("Differential Tests: HTML Escape, Bitset Popcount & RGBA8->OKLab Kernels")
struct NewKernelsDifferentialTests {
    private static let boundaryLengths = [
        0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 513, 1024
    ]

    @Test(
        "aemi_escape_html_text and aemi_escape_html_attr match scalar byte-for-byte across all sizes, caps, and fuzz inputs"
    )
    func htmlEscapeDifferential() {
        var rng = SeededRNG(seed: 0xE5CA_9E01_2026)

        // 1. All 256 byte values including control bytes (\0..\x1F, \n, \t, \r) and high UTF-8 bytes.
        let allBytes = (0 ..< 256).map(UInt8.init)
        verifyHTMLEscapeParity(input: allBytes, cap: 2048)
        for tightCap in [0, 1, 2, 3, 4, 5, 6, 7, 15, 16, 17, 31, 32, 63, 64, 65, 100] {
            verifyHTMLEscapeParity(input: allBytes, cap: tightCap)
        }

        // 2. Boundary lengths with single-special-byte placement at start, middle, end, and 16/32/64 boundaries.
        for len in Self.boundaryLengths {
            var clean = [UInt8](repeating: UInt8(ascii: "a"), count: len)
            for i in 0 ..< len where i % 19 == 0 { clean[i] = UInt8(ascii: "\n") }
            verifyHTMLEscapeParity(input: clean, cap: max(64, len * 6))
            if len > 0 {
                for pos in Set([0, len / 2, len - 1, min(len - 1, 15), min(len - 1, 16), min(len - 1, 63)]) {
                    for special in [
                        UInt8(ascii: "&"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "\""), UInt8(ascii: "'")
                    ] {
                        var mutated = clean
                        mutated[pos] = special
                        verifyHTMLEscapeParity(input: mutated, cap: max(64, len * 6))
                        verifyHTMLEscapeParity(input: mutated, cap: max(6, len))
                    }
                }
            }
        }

        // 3. 100 randomized fuzz buffers mixing prose, newlines, code, and dense entities.
        let alphabet: [UInt8] = Array("abcde\n\t\r &<>\"'0123456789/=:;".utf8)
        for _ in 0 ..< 100 {
            let len = Int(rng.next() % 512)
            var buf: [UInt8] = []
            buf.reserveCapacity(len)
            for _ in 0 ..< len {
                buf.append(alphabet[Int(rng.next() % UInt64(alphabet.count))])
            }
            verifyHTMLEscapeParity(input: buf, cap: max(64, len * 6))
            // Streaming resumption with tight 16-byte destination chunks.
            verifyStreamingEscapeParity(input: buf, chunkCap: 16)
        }
    }

    private func verifyHTMLEscapeParity(input: [UInt8], cap: Int) {
        var simdOut = [UInt8](repeating: 0xCC, count: max(1, cap))
        var scalarOut = [UInt8](repeating: 0xCC, count: max(1, cap))
        let dummy: [UInt8] = [0]

        let textSimd = (input.isEmpty ? dummy : input)
            .withUnsafeBufferPointer { src in
                simdOut.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLText(
                        dst: dst.baseAddress!,
                        dstCap: cap,
                        src: src.baseAddress!,
                        srcLen: input.count
                    )
                }
            }
        let textScalar = (input.isEmpty ? dummy : input)
            .withUnsafeBufferPointer { src in
                scalarOut.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLTextScalar(
                        dst: dst.baseAddress!,
                        dstCap: cap,
                        src: src.baseAddress!,
                        srcLen: input.count
                    )
                }
            }
        #expect(textSimd.written == textScalar.written)
        #expect(textSimd.consumed == textScalar.consumed)
        #expect(Array(simdOut.prefix(textSimd.written)) == Array(scalarOut.prefix(textScalar.written)))

        let attrSimd = (input.isEmpty ? dummy : input)
            .withUnsafeBufferPointer { src in
                simdOut.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLAttribute(
                        dst: dst.baseAddress!,
                        dstCap: cap,
                        src: src.baseAddress!,
                        srcLen: input.count
                    )
                }
            }
        let attrScalar = (input.isEmpty ? dummy : input)
            .withUnsafeBufferPointer { src in
                scalarOut.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLAttributeScalar(
                        dst: dst.baseAddress!,
                        dstCap: cap,
                        src: src.baseAddress!,
                        srcLen: input.count
                    )
                }
            }
        #expect(attrSimd.written == attrScalar.written)
        #expect(attrSimd.consumed == attrScalar.consumed)
        #expect(Array(simdOut.prefix(attrSimd.written)) == Array(scalarOut.prefix(attrScalar.written)))
    }

    private func verifyStreamingEscapeParity(input: [UInt8], chunkCap: Int) {
        var simdAcc: [UInt8] = []
        var scalarAcc: [UInt8] = []
        var scratch = [UInt8](repeating: 0, count: chunkCap)

        var off = 0
        while off < input.count {
            let res = input.withUnsafeBufferPointer { src in
                scratch.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLAttribute(
                        dst: dst.baseAddress!,
                        dstCap: chunkCap,
                        src: src.baseAddress!.advanced(by: off),
                        srcLen: input.count - off
                    )
                }
            }
            #expect(res.consumed > 0)
            simdAcc.append(contentsOf: scratch.prefix(res.written))
            off += res.consumed
        }

        off = 0
        while off < input.count {
            let res = input.withUnsafeBufferPointer { src in
                scratch.withUnsafeMutableBufferPointer { dst in
                    AemiKernels.escapeHTMLAttributeScalar(
                        dst: dst.baseAddress!,
                        dstCap: chunkCap,
                        src: src.baseAddress!.advanced(by: off),
                        srcLen: input.count - off
                    )
                }
            }
            #expect(res.consumed > 0)
            scalarAcc.append(contentsOf: scratch.prefix(res.written))
            off += res.consumed
        }
        #expect(simdAcc == scalarAcc)
    }

    @Test("aemi_bitset_and/or_popcnt_u64 matches scalar bit-for-bit and cardinality across all word counts")
    func bitsetAndOrPopcountDifferential() {
        var rng = SeededRNG(seed: 0xB175_E702_2026)
        let wordCounts = [0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 31, 64, 127, 240, 248, 512, 1024, 1025]

        for n in wordCounts {
            var a = [UInt64](repeating: 0, count: n)
            var b = [UInt64](repeating: 0, count: n)
            for i in 0 ..< n {
                a[i] = rng.next()
                b[i] = rng.next()
            }
            var dstSimd = [UInt64](repeating: 0, count: n)
            var dstScalar = [UInt64](repeating: 0, count: n)

            let popAndSimd = dstSimd.withUnsafeMutableBufferPointer { d in
                a.withUnsafeBufferPointer { pa in
                    b.withUnsafeBufferPointer { pb in
                        guard let pd = d.baseAddress, let qa = pa.baseAddress, let qb = pb.baseAddress else { return 0 }
                        return AemiKernels.bitsetAndPopcount(dst: pd, a: qa, b: qb, count: n)
                    }
                }
            }
            let popAndScalar = dstScalar.withUnsafeMutableBufferPointer { d in
                a.withUnsafeBufferPointer { pa in
                    b.withUnsafeBufferPointer { pb in
                        guard let pd = d.baseAddress, let qa = pa.baseAddress, let qb = pb.baseAddress else { return 0 }
                        return AemiKernels.bitsetAndPopcountScalar(dst: pd, a: qa, b: qb, count: n)
                    }
                }
            }
            #expect(popAndSimd == popAndScalar)
            #expect(dstSimd == dstScalar)

            let popOrSimd = dstSimd.withUnsafeMutableBufferPointer { d in
                a.withUnsafeBufferPointer { pa in
                    b.withUnsafeBufferPointer { pb in
                        guard let pd = d.baseAddress, let qa = pa.baseAddress, let qb = pb.baseAddress else { return 0 }
                        return AemiKernels.bitsetOrPopcount(dst: pd, a: qa, b: qb, count: n)
                    }
                }
            }
            let popOrScalar = dstScalar.withUnsafeMutableBufferPointer { d in
                a.withUnsafeBufferPointer { pa in
                    b.withUnsafeBufferPointer { pb in
                        guard let pd = d.baseAddress, let qa = pa.baseAddress, let qb = pb.baseAddress else { return 0 }
                        return AemiKernels.bitsetOrPopcountScalar(dst: pd, a: qa, b: qb, count: n)
                    }
                }
            }
            #expect(popOrSimd == popOrScalar)
            #expect(dstSimd == dstScalar)
        }

        // Dense RoaringBitmap intersection/union parity (> 4096 elements per container).
        var bmA = RoaringBitmap()
        var bmB = RoaringBitmap()
        for v in stride(from: UInt32(0), to: 12_000, by: 2) { bmA.insert(v) }
        for v in stride(from: UInt32(0), to: 12_000, by: 3) { bmB.insert(v) }
        let inter = bmA.intersection(bmB)
        let uni = bmA.union(bmB)
        #expect(inter.cardinality == 2000)
        #expect(uni.cardinality == 8000)
    }

    @Test("aemi_rgba8_to_oklab_f32 matches scalar oracle and Double AemiColor.OKLab within 2e-6 across RGB cube")
    func rgba8ToOKLabDifferential() {
        // Test 16x16x16 = 4,096 RGB cube points + exact black/white/primaries + odd tail lengths.
        var rgba: [UInt8] = []
        for rStep in 0 ..< 16 {
            for gStep in 0 ..< 16 {
                for bStep in 0 ..< 16 {
                    rgba.append(UInt8(rStep * 17))
                    rgba.append(UInt8(gStep * 17))
                    rgba.append(UInt8(bStep * 17))
                    rgba.append(255)
                }
            }
        }
        // Append 3 extra pixels to exercise non-multiple-of-4/8 SIMD tails.
        rgba.append(contentsOf: [0, 0, 0, 255, 255, 255, 255, 255, 1, 2, 3, 255])
        let n = rgba.count / 4

        var simdL = [Float](repeating: 0, count: n)
        var simdA = [Float](repeating: 0, count: n)
        var simdB = [Float](repeating: 0, count: n)
        var scalL = [Float](repeating: 0, count: n)
        var scalA = [Float](repeating: 0, count: n)
        var scalB = [Float](repeating: 0, count: n)

        rgba.withUnsafeBufferPointer { src in
            simdL.withUnsafeMutableBufferPointer { l in
                simdA.withUnsafeMutableBufferPointer { a in
                    simdB.withUnsafeMutableBufferPointer { b in
                        AemiKernels.rgba8ToOKLab(
                            rgba: src.baseAddress!,
                            pixelCount: n,
                            outL: l.baseAddress!,
                            outA: a.baseAddress!,
                            outB: b.baseAddress!
                        )
                    }
                }
            }
            scalL.withUnsafeMutableBufferPointer { l in
                scalA.withUnsafeMutableBufferPointer { a in
                    scalB.withUnsafeMutableBufferPointer { b in
                        AemiKernels.rgba8ToOKLabScalar(
                            rgba: src.baseAddress!,
                            pixelCount: n,
                            outL: l.baseAddress!,
                            outA: a.baseAddress!,
                            outB: b.baseAddress!
                        )
                    }
                }
            }
        }

        var maxDiffSimdVsScalar: Float = 0
        var maxDiffVsDouble: Double = 0
        for i in 0 ..< n {
            maxDiffSimdVsScalar = max(maxDiffSimdVsScalar, abs(simdL[i] - scalL[i]))
            maxDiffSimdVsScalar = max(maxDiffSimdVsScalar, abs(simdA[i] - scalA[i]))
            maxDiffSimdVsScalar = max(maxDiffSimdVsScalar, abs(simdB[i] - scalB[i]))

            let rgb = RGB(
                red: Double(rgba[i * 4]) / 255.0,
                green: Double(rgba[i * 4 + 1]) / 255.0,
                blue: Double(rgba[i * 4 + 2]) / 255.0
            )
            let ref = OKLab(rgb)
            maxDiffVsDouble = max(maxDiffVsDouble, abs(Double(simdL[i]) - ref.lightness))
            maxDiffVsDouble = max(maxDiffVsDouble, abs(Double(simdA[i]) - ref.a))
            maxDiffVsDouble = max(maxDiffVsDouble, abs(Double(simdB[i]) - ref.b))
        }
        #expect(maxDiffSimdVsScalar < 1e-6)
        #expect(maxDiffVsDouble < 2e-6)
    }
}
