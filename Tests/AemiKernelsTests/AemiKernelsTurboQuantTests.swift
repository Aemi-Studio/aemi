import AemiKernels
import AemiTestKit
import Testing

/// Strict differential, bit-exactness, bounds, mask-skip, and layout-roundtrip tests for the
/// TurboQuant / Extended RaBitQ SIMD kernels (`aemi_wht_block_f32`, `aemi_permute_scale_f32`,
/// `aemi_tq_score_u4_lut`, `aemi_tq_score_u4_smmla`, `aemi_tq_score_u2_lut`, `aemi_tq_scan_sign1`,
/// `aemi_tq_rescore_f32`).
@Suite("TurboQuant SIMD kernels")
struct AemiKernelsTurboQuantTests {
    @Test func `whtBlockFloat SIMD matches scalar bit-for-bit across all block sizes`() {
        var rng = SeededRNG(seed: 0x5451_5748_5430_0001)
        for block in [8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096] {
            let inv = 1.0 / Float(block).squareRoot()
            var fast = (0 ..< block).map { _ in Float(Int(rng.next() % 2001) - 1000) / 500.0 }
            var scalar = fast
            fast.withUnsafeMutableBufferPointer { buf in
                AemiKernels.whtBlockFloat(buf.baseAddress!, block: block, invSqrtBlock: inv, backend: .fastest)
            }
            scalar.withUnsafeMutableBufferPointer { buf in
                AemiKernels.whtBlockFloat(buf.baseAddress!, block: block, invSqrtBlock: inv, backend: .scalar)
            }
            for i in 0 ..< block {
                #expect(
                    fast[i].bitPattern == scalar[i].bitPattern,
                    "WHT block=\(block) lane=\(i): fast=\(fast[i]) scalar=\(scalar[i])"
                )
            }
        }
    }

    @Test func `permuteScaleFloat matches scalar across modes and rejects out-of-bounds indices`() {
        let len = 64
        let src = (0 ..< len).map { Float($0) * 0.25 - 4.0 }
        let perm = (0 ..< len).map { UInt32((len - 1) - $0) }
        let signs = (0 ..< len).map { ($0 & 1) == 0 ? Float(1) : Float(-1) }
        for mode: UInt32 in [0, 1, 2] {
            var dstFast = [Float](repeating: 0, count: len)
            var dstScalar = [Float](repeating: 0, count: len)
            let okFast = src.withUnsafeBufferPointer { sp in
                perm.withUnsafeBufferPointer { pp in
                    signs.withUnsafeBufferPointer { sgp in
                        dstFast.withUnsafeMutableBufferPointer { dp in
                            AemiKernels.permuteScaleFloat(
                                from: sp.baseAddress!,
                                permutation: pp.baseAddress!,
                                signs: sgp.baseAddress!,
                                scale: (0.375, mode),
                                into: dp.baseAddress!,
                                count: len,
                                backend: .fastest
                            )
                        }
                    }
                }
            }
            let okScalar = src.withUnsafeBufferPointer { sp in
                perm.withUnsafeBufferPointer { pp in
                    signs.withUnsafeBufferPointer { sgp in
                        dstScalar.withUnsafeMutableBufferPointer { dp in
                            AemiKernels.permuteScaleFloat(
                                from: sp.baseAddress!,
                                permutation: pp.baseAddress!,
                                signs: sgp.baseAddress!,
                                scale: (0.375, mode),
                                into: dp.baseAddress!,
                                count: len,
                                backend: .scalar
                            )
                        }
                    }
                }
            }
            #expect(okFast && okScalar)
            #expect(dstFast.map(\.bitPattern) == dstScalar.map(\.bitPattern))
        }
        var badPerm = perm
        badPerm[17] = UInt32(len)
        var dst = [Float](repeating: 0, count: len)
        let ok = src.withUnsafeBufferPointer { sp in
            badPerm.withUnsafeBufferPointer { pp in
                dst.withUnsafeMutableBufferPointer { dp in
                    AemiKernels.permuteScaleFloat(
                        from: sp.baseAddress!,
                        permutation: pp.baseAddress!,
                        signs: nil,
                        into: dp.baseAddress!,
                        count: len
                    )
                }
            }
        }
        #expect(!ok)
    }

    @Test
    func `u4 LUT, u4 SMMLA (vm8), u2 LUT, sign1 scan, and f32 rescore match scalar across ragged tails and masks`() {
        var rng = SeededRNG(seed: 0x5451_5343_4F52_0002)
        for vectorCount in [1, 7, 31, 32, 33, 64, 97, 160] {
            let dim = 64
            let nGroups4 = dim / 2
            let nGroups2 = dim / 4
            let nBlocks = (vectorCount + 31) / 32
            let blocked4 = (0 ..< nBlocks * nGroups4 * 32).map { _ in UInt8(rng.next() & 0xFF) }
            let blocked2 = (0 ..< nBlocks * nGroups2 * 32).map { _ in UInt8(rng.next() & 0xFF) }
            let luts4 = (0 ..< nGroups4 * 32).map { _ in UInt8(rng.next() % 128) }
            let luts2 = (0 ..< nGroups2 * 32).map { _ in UInt8(rng.next() % 128) }
            let vecScales = (0 ..< vectorCount).map { _ in Float(rng.next() % 200 + 1) / 100.0 }
            let maskWords = (vectorCount + 63) / 64
            var mask = (0 ..< maskWords).map { _ in rng.next() }
            if maskWords > 1 { mask[0] = 0 }

            verifyU4LUT(
                blocked4: blocked4,
                luts4: luts4,
                vecScales: vecScales,
                mask: mask,
                nGroups4: nGroups4,
                vectorCount: vectorCount
            )
            let vm8 = verifyVM8AndSMMLA(
                blocked4: blocked4,
                vecScales: vecScales,
                mask: mask,
                nBlocks: nBlocks,
                nGroups4: nGroups4,
                vectorCount: vectorCount,
                rng: &rng
            )
            verifyU2LUT(
                blocked2: blocked2,
                luts2: luts2,
                vecScales: vecScales,
                nGroups2: nGroups2,
                vectorCount: vectorCount
            )
            verifySign1AndRescore(
                blocked4: blocked4,
                vm8: vm8,
                vecScales: vecScales,
                mask: mask,
                dim: dim,
                nGroups4: nGroups4,
                vectorCount: vectorCount,
                rng: &rng
            )
        }
    }

    private func verifyU4LUT(
        blocked4: [UInt8],
        luts4: [UInt8],
        vecScales: [Float],
        mask: [UInt64],
        nGroups4: Int,
        vectorCount: Int
    ) {
        for useMask in [false, true] {
            var outFast = [Float](repeating: 0, count: vectorCount)
            var outScalar = [Float](repeating: 0, count: vectorCount)
            blocked4.withUnsafeBufferPointer { bp in
                luts4.withUnsafeBufferPointer { lp in
                    vecScales.withUnsafeBufferPointer { vp in
                        mask.withUnsafeBufferPointer { mp in
                            let corpus = AemiKernels.TurboQuantCorpus(
                                blockedCodes: bp.baseAddress!,
                                vectorScales: vp.baseAddress!,
                                groupCount: nGroups4,
                                vectorCount: vectorCount,
                                mask: useMask ? mp.baseAddress : nil
                            )
                            let query = AemiKernels.TurboQuantLUTQuery(
                                luts: lp.baseAddress!,
                                scale: 0.0125,
                                bias: -1.5
                            )
                            outFast.withUnsafeMutableBufferPointer { op in
                                AemiKernels.turboQuantScoreU4LUT(
                                    corpus: corpus,
                                    query: query,
                                    into: op.baseAddress!,
                                    backend: .fastest
                                )
                            }
                            outScalar.withUnsafeMutableBufferPointer { op in
                                AemiKernels.turboQuantScoreU4LUT(
                                    corpus: corpus,
                                    query: query,
                                    into: op.baseAddress!,
                                    backend: .scalar
                                )
                            }
                        }
                    }
                }
            }
            for v in 0 ..< vectorCount {
                if outScalar[v].isInfinite {
                    #expect(outFast[v] == outScalar[v])
                } else {
                    #expect(abs(outFast[v] - outScalar[v]) < 1e-4)
                }
            }
        }
    }

    private func verifyVM8AndSMMLA(
        blocked4: [UInt8],
        vecScales: [Float],
        mask: [UInt64],
        nBlocks: Int,
        nGroups4: Int,
        vectorCount: Int,
        rng: inout SeededRNG
    ) -> [UInt8] {
        var vm8 = blocked4
        vm8.withUnsafeMutableBufferPointer { bp in
            AemiKernels.turboQuantSeqToVM8(bp.baseAddress!, blockCount: nBlocks, groupCount: nGroups4)
        }
        var roundtrip = vm8
        roundtrip.withUnsafeMutableBufferPointer { bp in
            AemiKernels.turboQuantVM8ToSeq(bp.baseAddress!, blockCount: nBlocks, groupCount: nGroups4)
        }
        #expect(roundtrip == blocked4)

        let centI8: [Int8] = (-8 ..< 8).map { Int8($0 * 15) }
        let qEvenI8 = (0 ..< nGroups4).map { _ in Int8(truncatingIfNeeded: Int(rng.next() % 201) - 100) }
        let qOddI8 = (0 ..< nGroups4).map { _ in Int8(truncatingIfNeeded: Int(rng.next() % 201) - 100) }
        for useMask in [false, true] {
            var smFast = [Float](repeating: 0, count: vectorCount)
            var smScalar = [Float](repeating: 0, count: vectorCount)
            vm8.withUnsafeBufferPointer { bp in
                centI8.withUnsafeBufferPointer { cp in
                    qEvenI8.withUnsafeBufferPointer { qep in
                        qOddI8.withUnsafeBufferPointer { qop in
                            vecScales.withUnsafeBufferPointer { vp in
                                mask.withUnsafeBufferPointer { mp in
                                    let corpus = AemiKernels.TurboQuantCorpus(
                                        blockedCodes: bp.baseAddress!,
                                        vectorScales: vp.baseAddress!,
                                        groupCount: nGroups4,
                                        vectorCount: vectorCount,
                                        mask: useMask ? mp.baseAddress : nil
                                    )
                                    let query = AemiKernels.TurboQuantSMMLAQuery(
                                        centroidsInt8: cp.baseAddress!,
                                        queryEvenInt8: qep.baseAddress!,
                                        queryOddInt8: qop.baseAddress!,
                                        queryScale: 0.00025
                                    )
                                    smFast.withUnsafeMutableBufferPointer { op in
                                        AemiKernels.turboQuantScoreU4SMMLA(
                                            corpus: corpus,
                                            query: query,
                                            into: op.baseAddress!,
                                            backend: .fastest
                                        )
                                    }
                                    smScalar.withUnsafeMutableBufferPointer { op in
                                        AemiKernels.turboQuantScoreU4SMMLA(
                                            corpus: corpus,
                                            query: query,
                                            into: op.baseAddress!,
                                            backend: .scalar
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
            for v in 0 ..< vectorCount {
                #expect(smFast[v].bitPattern == smScalar[v].bitPattern)
            }
        }

        let q1EvenI8 = (0 ..< nGroups4).map { _ in Int8(truncatingIfNeeded: Int(rng.next() % 201) - 100) }
        let q1OddI8 = (0 ..< nGroups4).map { _ in Int8(truncatingIfNeeded: Int(rng.next() % 201) - 100) }
        verifySMMLABatch2(
            vm8: vm8,
            centI8: centI8,
            q0Even: qEvenI8,
            q0Odd: qOddI8,
            q1Even: q1EvenI8,
            q1Odd: q1OddI8,
            vecScales: vecScales,
            mask: mask,
            nGroups4: nGroups4,
            vectorCount: vectorCount
        )
        return vm8
    }

    private func verifySMMLABatch2(
        vm8: [UInt8],
        centI8: [Int8],
        q0Even: [Int8],
        q0Odd: [Int8],
        q1Even: [Int8],
        q1Odd: [Int8],
        vecScales: [Float],
        mask: [UInt64],
        nGroups4: Int,
        vectorCount: Int
    ) {
        for useMask in [false, true] {
            var b0Fast = [Float](repeating: 0, count: vectorCount)
            var b1Fast = [Float](repeating: 0, count: vectorCount)
            var b0Scalar = [Float](repeating: 0, count: vectorCount)
            var b1Scalar = [Float](repeating: 0, count: vectorCount)
            vm8.withUnsafeBufferPointer { bp in
                centI8.withUnsafeBufferPointer { cp in
                    q0Even.withUnsafeBufferPointer { q0ep in
                        q0Odd.withUnsafeBufferPointer { q0op in
                            q1Even.withUnsafeBufferPointer { q1ep in
                                q1Odd.withUnsafeBufferPointer { q1op in
                                    vecScales.withUnsafeBufferPointer { vp in
                                        mask.withUnsafeBufferPointer { mp in
                                            let corpus = AemiKernels.TurboQuantCorpus(
                                                blockedCodes: bp.baseAddress!,
                                                vectorScales: vp.baseAddress!,
                                                groupCount: nGroups4,
                                                vectorCount: vectorCount,
                                                mask: useMask ? mp.baseAddress : nil
                                            )
                                            let q0 = AemiKernels.TurboQuantSMMLAQuery(
                                                centroidsInt8: cp.baseAddress!,
                                                queryEvenInt8: q0ep.baseAddress!,
                                                queryOddInt8: q0op.baseAddress!,
                                                queryScale: 0.00025
                                            )
                                            let q1 = AemiKernels.TurboQuantSMMLAQuery(
                                                centroidsInt8: cp.baseAddress!,
                                                queryEvenInt8: q1ep.baseAddress!,
                                                queryOddInt8: q1op.baseAddress!,
                                                queryScale: 0.00031
                                            )
                                            b0Fast.withUnsafeMutableBufferPointer { o0 in
                                                b1Fast.withUnsafeMutableBufferPointer { o1 in
                                                    AemiKernels.turboQuantScoreU4SMMLABatch2(
                                                        corpus: corpus,
                                                        query0: q0,
                                                        query1: q1,
                                                        out0: o0.baseAddress!,
                                                        out1: o1.baseAddress!,
                                                        backend: .fastest
                                                    )
                                                }
                                            }
                                            b0Scalar.withUnsafeMutableBufferPointer { o0 in
                                                b1Scalar.withUnsafeMutableBufferPointer { o1 in
                                                    AemiKernels.turboQuantScoreU4SMMLABatch2(
                                                        corpus: corpus,
                                                        query0: q0,
                                                        query1: q1,
                                                        out0: o0.baseAddress!,
                                                        out1: o1.baseAddress!,
                                                        backend: .scalar
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(b0Fast.map(\.bitPattern) == b0Scalar.map(\.bitPattern))
            #expect(b1Fast.map(\.bitPattern) == b1Scalar.map(\.bitPattern))
        }
    }

    private func verifyU2LUT(
        blocked2: [UInt8],
        luts2: [UInt8],
        vecScales: [Float],
        nGroups2: Int,
        vectorCount: Int
    ) {
        var u2Fast = [Float](repeating: 0, count: vectorCount)
        var u2Scalar = [Float](repeating: 0, count: vectorCount)
        blocked2.withUnsafeBufferPointer { bp in
            luts2.withUnsafeBufferPointer { lp in
                vecScales.withUnsafeBufferPointer { vp in
                    let corpus = AemiKernels.TurboQuantCorpus(
                        blockedCodes: bp.baseAddress!,
                        vectorScales: vp.baseAddress!,
                        groupCount: nGroups2,
                        vectorCount: vectorCount
                    )
                    let query = AemiKernels.TurboQuantLUTQuery(luts: lp.baseAddress!, scale: 0.02, bias: -0.75)
                    u2Fast.withUnsafeMutableBufferPointer { op in
                        AemiKernels.turboQuantScoreU2LUT(
                            corpus: corpus,
                            query: query,
                            into: op.baseAddress!,
                            backend: .fastest
                        )
                    }
                    u2Scalar.withUnsafeMutableBufferPointer { op in
                        AemiKernels.turboQuantScoreU2LUT(
                            corpus: corpus,
                            query: query,
                            into: op.baseAddress!,
                            backend: .scalar
                        )
                    }
                }
            }
        }
        for v in 0 ..< vectorCount {
            #expect(abs(u2Fast[v] - u2Scalar[v]) < 1e-4)
        }
    }

    private func verifySign1AndRescore(
        blocked4: [UInt8],
        vm8: [UInt8],
        vecScales: [Float],
        mask: [UInt64],
        dim: Int,
        nGroups4: Int,
        vectorCount: Int,
        rng: inout SeededRNG
    ) {
        let width = dim / 8
        let qPlanes = (0 ..< 4 * width).map { _ in UInt8(rng.next() & 0xFF) }
        let signs = (0 ..< vectorCount * width).map { _ in UInt8(rng.next() & 0xFF) }
        var sFast = [UInt32](repeating: 0, count: vectorCount)
        var sScalar = [UInt32](repeating: 0, count: vectorCount)
        qPlanes.withUnsafeBufferPointer { qp in
            signs.withUnsafeBufferPointer { sp in
                mask.withUnsafeBufferPointer { mp in
                    sFast.withUnsafeMutableBufferPointer { op in
                        AemiKernels.turboQuantScanSign1(
                            queryPlanes: qp.baseAddress!,
                            signCorpus: sp.baseAddress!,
                            geometry: (width, vectorCount),
                            mask: mp.baseAddress!,
                            into: op.baseAddress!,
                            backend: .fastest
                        )
                    }
                    sScalar.withUnsafeMutableBufferPointer { op in
                        AemiKernels.turboQuantScanSign1(
                            queryPlanes: qp.baseAddress!,
                            signCorpus: sp.baseAddress!,
                            geometry: (width, vectorCount),
                            mask: mp.baseAddress!,
                            into: op.baseAddress!,
                            backend: .scalar
                        )
                    }
                }
            }
        }
        #expect(sFast == sScalar)

        let qRot = (0 ..< dim).map { _ in Float(Int(rng.next() % 2001) - 1000) / 500.0 }
        let cents4 = (0 ..< 16).map { Float($0) * 0.1 - 0.75 }
        let cands = (0 ..< min(vectorCount, 12)).map { UInt32($0) }
        var rSeq = [Float](repeating: 0, count: cands.count)
        var rVM8 = [Float](repeating: 0, count: cands.count)
        blocked4.withUnsafeBufferPointer { bp in
            vm8.withUnsafeBufferPointer { vp8 in
                qRot.withUnsafeBufferPointer { qp in
                    cents4.withUnsafeBufferPointer { cp in
                        vecScales.withUnsafeBufferPointer { sp in
                            cands.withUnsafeBufferPointer { ip in
                                let cSeq = AemiKernels.TurboQuantCorpus(
                                    blockedCodes: bp.baseAddress!,
                                    vectorScales: sp.baseAddress!,
                                    groupCount: nGroups4,
                                    vectorCount: vectorCount
                                )
                                let cVM8 = AemiKernels.TurboQuantCorpus(
                                    blockedCodes: vp8.baseAddress!,
                                    vectorScales: sp.baseAddress!,
                                    groupCount: nGroups4,
                                    vectorCount: vectorCount
                                )
                                let qSeq = AemiKernels.TurboQuantRescoreQuery(
                                    rotatedQuery: qp.baseAddress!,
                                    centroids: cp.baseAddress!,
                                    bits: 4,
                                    isVM8: false
                                )
                                let qVM8 = AemiKernels.TurboQuantRescoreQuery(
                                    rotatedQuery: qp.baseAddress!,
                                    centroids: cp.baseAddress!,
                                    bits: 4,
                                    isVM8: true
                                )
                                rSeq.withUnsafeMutableBufferPointer { op in
                                    AemiKernels.turboQuantRescoreFloat(
                                        corpus: cSeq,
                                        query: qSeq,
                                        candidates: ip.baseAddress!,
                                        candidateCount: cands.count,
                                        into: op.baseAddress!
                                    )
                                }
                                rVM8.withUnsafeMutableBufferPointer { op in
                                    AemiKernels.turboQuantRescoreFloat(
                                        corpus: cVM8,
                                        query: qVM8,
                                        candidates: ip.baseAddress!,
                                        candidateCount: cands.count,
                                        into: op.baseAddress!
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(rSeq.map(\.bitPattern) == rVM8.map(\.bitPattern))
    }
}
