import AemiKernel
import AemiKernels
import AemiTestKit
import Testing

/// Strict differential, edge-case, guard-page, and precision tests for the dense vector SIMD kernels
/// (`aemi_dot_f32`, `aemi_l2_norm_sq_f32`, `aemi_scale_f32`, `aemi_dot_i8_f32`, `aemi_gram_f32`) and
/// `AemiKernel.VectorMath`.
@Suite("Vector SIMD kernels")
struct AemiKernelsVectorTests {
    static let lengths = Array(0 ... 65) + [127, 128, 129, 255, 256, 384, 511, 512, 768, 1024, 1536]

    private static func approxEqual(_ a: Float, _ b: Float, rel: Float = 1e-4, absTol: Float = 1e-4) -> Bool {
        if a.isNaN && b.isNaN { return true }
        if a == b { return true }
        let diff = abs(a - b)
        return diff <= absTol || diff <= rel * max(abs(a), abs(b))
    }

    @Test func `dot, l2NormSquared, scale, and dotInt8 match scalar across all lengths and tails`() {
        var rng = SeededRNG(seed: 0x5EED_F320_1234_5678)
        for len in Self.lengths {
            var a = [Float](repeating: 0, count: len)
            var b = [Float](repeating: 0, count: len)
            var q = [Int8](repeating: 0, count: len)
            for i in 0 ..< len {
                a[i] = Float(Int(rng.next() % 2001) - 1000) / 100.0
                b[i] = Float(Int(rng.next() % 2001) - 1000) / 100.0
                q[i] = Int8(truncatingIfNeeded: rng.next() & 0xFF)
            }

            let dotFast = a.withUnsafeBufferPointer { pa in
                b.withUnsafeBufferPointer { pb in
                    guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return Float(0) }
                    return AemiKernels.dotFloat(ba, bb, count: len, backend: .fastest)
                }
            }
            let dotScalar = a.withUnsafeBufferPointer { pa in
                b.withUnsafeBufferPointer { pb in
                    guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return Float(0) }
                    return AemiKernels.dotFloat(ba, bb, count: len, backend: .scalar)
                }
            }
            #expect(Self.approxEqual(dotFast, dotScalar), "dot len=\(len) fast=\(dotFast) scalar=\(dotScalar)")

            let normFast = a.withUnsafeBufferPointer { pa in
                guard let ba = pa.baseAddress else { return Float(0) }
                return AemiKernels.l2NormSquaredFloat(ba, count: len, backend: .fastest)
            }
            let normScalar: Float = a.withUnsafeBufferPointer { pa in
                guard let ba = pa.baseAddress else { return 0 }
                return AemiKernels.l2NormSquaredFloat(ba, count: len, backend: .scalar)
            }
            #expect(Self.approxEqual(normFast, normScalar), "normSq len=\(len) fast=\(normFast) scalar=\(normScalar)")
        }
    }

    @Test func `dotInt8 and scale match scalar across all lengths and tails`() {
        var rng = SeededRNG(seed: 0x5EED_F320_9999_5678)
        for len in Self.lengths {
            var a = [Float](repeating: 0, count: len)
            var q = [Int8](repeating: 0, count: len)
            for i in 0 ..< len {
                a[i] = Float(Int(rng.next() % 2001) - 1000) / 100.0
                q[i] = Int8(truncatingIfNeeded: rng.next() & 0xFF)
            }

            let i8Fast: Float = a.withUnsafeBufferPointer { pa in
                q.withUnsafeBufferPointer { pq in
                    guard let ba = pa.baseAddress, let bq = pq.baseAddress else { return Float(0) }
                    return AemiKernels.dotInt8Float(query: ba, quantized: bq, count: len, backend: .fastest)
                }
            }
            let i8Scalar = a.withUnsafeBufferPointer { pa in
                q.withUnsafeBufferPointer { pq in
                    guard let ba = pa.baseAddress, let bq = pq.baseAddress else { return Float(0) }
                    return AemiKernels.dotInt8Float(query: ba, quantized: bq, count: len, backend: .scalar)
                }
            }
            #expect(Self.approxEqual(i8Fast, i8Scalar), "dotInt8 len=\(len) fast=\(i8Fast) scalar=\(i8Scalar)")

            let scale: Float = 0.375
            var dstFast = [Float](repeating: -999, count: len)
            var dstScalar = [Float](repeating: -999, count: len)
            var inPlace = a
            if len > 0 {
                a.withUnsafeBufferPointer { pa in
                    dstFast.withUnsafeMutableBufferPointer { pd in
                        AemiKernels.scaleFloat(
                            into: pd.baseAddress!,
                            from: pa.baseAddress!,
                            count: len,
                            by: scale,
                            backend: .fastest
                        )
                    }
                    dstScalar.withUnsafeMutableBufferPointer { pd in
                        AemiKernels.scaleFloat(
                            into: pd.baseAddress!,
                            from: pa.baseAddress!,
                            count: len,
                            by: scale,
                            backend: .scalar
                        )
                    }
                }
                inPlace.withUnsafeMutableBufferPointer { pp in
                    AemiKernels.scaleFloat(
                        into: pp.baseAddress!,
                        from: pp.baseAddress!,
                        count: len,
                        by: scale,
                        backend: .fastest
                    )
                }
                #expect(dstFast == dstScalar, "scale len=\(len)")
                #expect(inPlace == dstScalar, "scale in-place len=\(len)")
            }
        }
    }

    @Test func `gramMatrix matches scalar across tile and non-tile shapes and is strictly symmetric`() {
        var rng = SeededRNG(seed: 0x6AA1_4A7A_0001_0002)
        let shapes: [(Int, Int)] = [
            (0, 0), (0, 8), (5, 0), (1, 1), (1, 17), (3, 3), (3, 19),
            (4, 4), (4, 15), (4, 16), (4, 33), (5, 35), (7, 13), (8, 64), (13, 37), (21, 96)
        ]
        for (rows, dims) in shapes {
            var mat = [Float](repeating: 0, count: rows * dims)
            for i in 0 ..< mat.count { mat[i] = Float(Int(rng.next() % 201) - 100) / 50.0 }
            var fast = [Float](repeating: -1, count: rows * rows)
            var scalar = [Float](repeating: -1, count: rows * rows)
            if rows > 0 {
                mat.withUnsafeBufferPointer { pm in
                    fast.withUnsafeMutableBufferPointer { po in
                        let mPtr = pm.baseAddress ?? UnsafePointer<Float>(bitPattern: 4)!
                        AemiKernels.gramMatrixFloat(
                            matrix: mPtr,
                            rowCount: rows,
                            dimensions: dims,
                            into: po.baseAddress!,
                            backend: .fastest
                        )
                    }
                    scalar.withUnsafeMutableBufferPointer { po in
                        let mPtr = pm.baseAddress ?? UnsafePointer<Float>(bitPattern: 4)!
                        AemiKernels.gramMatrixFloat(
                            matrix: mPtr,
                            rowCount: rows,
                            dimensions: dims,
                            into: po.baseAddress!,
                            backend: .scalar
                        )
                    }
                }
            }
            for i in 0 ..< rows {
                for j in 0 ..< rows {
                    #expect(fast[i * rows + j] == fast[j * rows + i], "symmetry (\(rows)x\(dims)) at (\(i),\(j))")
                    #expect(
                        Self.approxEqual(fast[i * rows + j], scalar[i * rows + j]),
                        "gram (\(rows)x\(dims)) at (\(i),\(j)): fast=\(fast[i * rows + j]) scalar=\(scalar[i * rows + j])"
                    )
                }
            }
        }
    }

    @Test func `vector kernels stay strictly inside guard-page boundaries at both edges`() {
        let testLengths = Array(0 ... 35) + [63, 64, 65, 127, 128, 129, 384]
        for edge in GuardedBytes.Edge.allCases {
            for len in testLengths {
                let floatBytes = len * MemoryLayout<Float>.stride
                let patternA = [UInt8](repeating: 0x3F, count: floatBytes)
                let patternB = [UInt8](repeating: 0x3E, count: floatBytes)
                let patternI8 = [UInt8](repeating: 0x2A, count: len)
                GuardedBytes.with(patternA, against: edge) { rawA in
                    GuardedBytes.with(patternB, against: edge) { rawB in
                        let fa = UnsafeRawPointer(rawA).assumingMemoryBound(to: Float.self)
                        let fb = UnsafeRawPointer(rawB).assumingMemoryBound(to: Float.self)
                        let dFast = AemiKernels.dotFloat(fa, fb, count: len, backend: .fastest)
                        let dScalar = AemiKernels.dotFloat(fa, fb, count: len, backend: .scalar)
                        #expect(Self.approxEqual(dFast, dScalar))
                        let nFast = AemiKernels.l2NormSquaredFloat(fa, count: len, backend: .fastest)
                        let nScalar = AemiKernels.l2NormSquaredFloat(fa, count: len, backend: .scalar)
                        #expect(Self.approxEqual(nFast, nScalar))
                        AemiKernels.scaleFloat(
                            into: UnsafeMutableRawPointer(rawA).assumingMemoryBound(to: Float.self),
                            from: fa,
                            count: len,
                            by: 0.5,
                            backend: .fastest
                        )
                    }
                    GuardedBytes.with(patternI8, against: edge) { rawI8 in
                        let fa = UnsafeRawPointer(rawA).assumingMemoryBound(to: Float.self)
                        let fi8 = UnsafeRawPointer(rawI8).assumingMemoryBound(to: Int8.self)
                        let qFast = AemiKernels.dotInt8Float(query: fa, quantized: fi8, count: len, backend: .fastest)
                        let qScalar = AemiKernels.dotInt8Float(query: fa, quantized: fi8, count: len, backend: .scalar)
                        #expect(Self.approxEqual(qFast, qScalar))
                    }
                }
            }
        }
    }

    @Test func `VectorMath high-level API normalizes, computes cosine, int8 dot, and Gram matrix`() {
        var v: [Float] = [3, 4]
        VectorMath.normalizeInPlace(&v)
        #expect(Self.approxEqual(v[0], 0.6) && Self.approxEqual(v[1], 0.8))
        #expect(Self.approxEqual(VectorMath.cosineSimilarity([1, 2, 3], [2, 4, 6]), 1.0))
        #expect(VectorMath.cosineSimilarity([0, 0, 0], [1, 2, 3]) == 0)

        let query: [Float] = [1.5, -2.0, 0.5, 4.0]
        let payload: [UInt8] = [UInt8(bitPattern: 2), UInt8(bitPattern: -3), UInt8(bitPattern: 4), UInt8(bitPattern: 1)]
        let i8 = payload.withUnsafeBytes { VectorMath.dotInt8(query: query, quantized: $0) }
        let expectedI8: Float = 15.0
        #expect(Self.approxEqual(i8, expectedI8))

        let mat: [Float] = [1, 0, 0, 1, 0.6, 0.8]
        let gram = VectorMath.gramMatrix(matrix: mat, rowCount: 3, dimensions: 2)
        #expect(gram.count == 9)
        #expect(Self.approxEqual(gram[0], 1.0) && Self.approxEqual(gram[1], 0.0) && Self.approxEqual(gram[2], 0.6))
        #expect(Self.approxEqual(gram[5], 0.8) && Self.approxEqual(gram[8], 1.0))
    }

    @Test func `rabitqScan4 and rowPopcount match scalar across 64-byte and odd widths`() {
        var rng = SeededRNG(seed: 0x5261_4269_7451_BEEF)
        for width in [8, 16, 32, 48, 64, 96] {
            let count = 37
            var planes = [UInt8](repeating: 0, count: 4 * width)
            var corpus = [UInt8](repeating: 0, count: count * width)
            for i in planes.indices { planes[i] = UInt8(truncatingIfNeeded: rng.next()) }
            for i in corpus.indices { corpus[i] = UInt8(truncatingIfNeeded: rng.next()) }

            var fast = [UInt32](repeating: 0, count: count)
            var scalar = [UInt32](repeating: 0, count: count)
            planes.withUnsafeBufferPointer { qp in
                corpus.withUnsafeBufferPointer { cp in
                    fast.withUnsafeMutableBufferPointer { op in
                        AemiKernels.rabitqScan4(
                            queryPlanes: qp.baseAddress!,
                            corpus: cp.baseAddress!,
                            width: width,
                            count: count,
                            into: op.baseAddress!,
                            backend: .fastest
                        )
                    }
                    scalar.withUnsafeMutableBufferPointer { op in
                        AemiKernels.rabitqScan4(
                            queryPlanes: qp.baseAddress!,
                            corpus: cp.baseAddress!,
                            width: width,
                            count: count,
                            into: op.baseAddress!,
                            backend: .scalar
                        )
                    }
                }
            }
            #expect(fast == scalar, "rabitqScan4 width=\(width)")

            let popsFast = VectorMath.rowPopcount(corpus: corpus, width: width)
            var popsScalar = [UInt16](repeating: 0, count: count)
            corpus.withUnsafeBufferPointer { cp in
                popsScalar.withUnsafeMutableBufferPointer { op in
                    AemiKernels.rowPopcount(
                        corpus: cp.baseAddress!,
                        width: width,
                        count: count,
                        into: op.baseAddress!,
                        backend: .scalar
                    )
                }
            }
            #expect(popsFast == popsScalar, "rowPopcount width=\(width)")
        }
    }
}
