internal import AemiKernels

#if canImport(Accelerate) && !hasFeature(Embedded)
    private import Accelerate
#endif

/// Dense vector similarity and Gram-matrix operations shared across every semantic/embedding engine in the
/// family (`dolly`, `deadwood`, `arcleak`, `AemiSearch`, `analyzerkit`).
///
/// Uses `CAemiKernels`' portable SIMD kernels (`aemi_dot_f32`, `aemi_l2_norm_sq_f32`, `aemi_scale_f32`,
/// `aemi_dot_i8_f32`, `aemi_gram_f32`) everywhere — arm64 NEON, x86-64 AVX2+FMA / SSE2, and Embedded Swift —
/// and opportunistically routes large dense Gram matrices (`rowCount >= 2048` on Apple platforms) through
/// `Accelerate`'s AMX-backed `vDSP_mmul` where AMX outperforms NEON.
public enum VectorMath {
    /// Single-precision dot product of `a` and `b`. Precondition: `a.count == b.count`.
    @inlinable
    public static func dot(_ a: [Float], _ b: [Float]) -> Float {
        precondition(a.count == b.count, "VectorMath.dot: dimension mismatch")
        let n = a.count
        guard n > 0 else { return 0 }
        return dotKernel(a, b, count: n)
    }

    @usableFromInline
    static func dotKernel(_ a: [Float], _ b: [Float], count: Int) -> Float {
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return 0 }
                return unsafe AemiKernels.dotFloat(ba, bb, count: count)
            }
        }
    }

    /// Squared L2 norm `Σ v[i]^2`.
    @inlinable
    public static func l2NormSquared(_ v: [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        return l2NormSquaredKernel(v)
    }

    @usableFromInline
    static func l2NormSquaredKernel(_ v: [Float]) -> Float {
        v.withUnsafeBufferPointer { pv in
            guard let base = pv.baseAddress else { return 0 }
            return unsafe AemiKernels.l2NormSquaredFloat(base, count: pv.count)
        }
    }

    /// L2-normalizes `v` in place; leaves a zero vector unchanged.
    @inlinable
    public static func normalizeInPlace(_ v: inout [Float]) {
        let normSq = l2NormSquared(v)
        guard normSq > 0 else { return }
        let inv = 1.0 / normSq.squareRoot()
        scaleInPlaceKernel(&v, by: inv)
    }

    /// Returns an L2-normalized copy of `v` (zero vector returned unchanged).
    @inlinable
    public static func normalized(_ v: [Float]) -> [Float] {
        var copy = v
        normalizeInPlace(&copy)
        return copy
    }

    @usableFromInline
    static func scaleInPlaceKernel(_ v: inout [Float], by scale: Float) {
        let count = v.count
        guard count > 0 else { return }
        v.withUnsafeMutableBufferPointer { pv in
            guard let base = pv.baseAddress else { return }
            unsafe AemiKernels.scaleFloat(into: base, from: base, count: count, by: scale)
        }
    }

    /// Cosine similarity of two unnormalized vectors, or `0` if either has zero norm.
    /// Precondition: `a.count == b.count`.
    @inlinable
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        precondition(a.count == b.count, "VectorMath.cosineSimilarity: dimension mismatch")
        let na = l2NormSquared(a)
        let nb = l2NormSquared(b)
        let denom = (na * nb).squareRoot()
        guard denom > 0 else { return 0 }
        return dot(a, b) / denom
    }

    /// Mixed-precision dot product of full-precision `query` and signed `int8` payload bytes
    /// (first `query.count` bytes interpreted as `Int8`).
    public static func dotInt8(query: [Float], quantized: UnsafeRawBufferPointer) -> Float {
        let n = query.count
        guard n > 0, quantized.count >= n, let qBase = quantized.baseAddress else { return 0 }
        return query.withUnsafeBufferPointer { pq in
            guard let base = pq.baseAddress else { return 0 }
            return unsafe AemiKernels.dotInt8Float(
                query: base,
                quantized: qBase.assumingMemoryBound(to: Int8.self),
                count: n
            )
        }
    }

    /// Symmetric Gram matrix `C = A * A^T` (`rowCount x rowCount`, row-major) for row-major `matrix`
    /// (`rowCount x dimensions`). For already L2-normalized rows, `C[i * rowCount + j]` is the exact
    /// pairwise cosine similarity between row `i` and row `j`.
    public static func gramMatrix(matrix: [Float], rowCount: Int, dimensions: Int) -> [Float] {
        precondition(rowCount >= 0 && dimensions >= 0, "VectorMath.gramMatrix: negative shape")
        precondition(matrix.count >= rowCount * dimensions, "VectorMath.gramMatrix: buffer too small")
        guard rowCount > 0 else { return [] }
        if dimensions == 0 { return [Float](repeating: 0, count: rowCount * rowCount) }

        var out = [Float](repeating: 0, count: rowCount * rowCount)
        #if canImport(Accelerate) && !hasFeature(Embedded)
            // For large matrices (>= 2048 rows), Apple Silicon AMX via Accelerate vDSP_mtrans + vDSP_mmul overtakes
            // the 4x4 symmetric NEON micro-kernel; below 2048 rows, NEON matches or beats AMX via symmetry.
            if rowCount >= 2048, dimensions >= 16 {
                var transposed = [Float](repeating: 0, count: rowCount * dimensions)
                matrix.withUnsafeBufferPointer { pm in
                    transposed.withUnsafeMutableBufferPointer { pt in
                        out.withUnsafeMutableBufferPointer { po in
                            guard let aPtr = pm.baseAddress, let tPtr = pt.baseAddress, let cPtr = po.baseAddress else {
                                return
                            }
                            unsafe vDSP_mtrans(aPtr, 1, tPtr, 1, vDSP_Length(dimensions), vDSP_Length(rowCount))
                            unsafe vDSP_mmul(
                                aPtr,
                                1,
                                tPtr,
                                1,
                                cPtr,
                                1,
                                vDSP_Length(rowCount),
                                vDSP_Length(rowCount),
                                vDSP_Length(dimensions)
                            )
                        }
                    }
                }
                return out
            }
        #endif
        matrix.withUnsafeBufferPointer { pm in
            out.withUnsafeMutableBufferPointer { po in
                guard let aPtr = pm.baseAddress, let cPtr = po.baseAddress else { return }
                unsafe AemiKernels.gramMatrixFloat(
                    matrix: aPtr,
                    rowCount: rowCount,
                    dimensions: dimensions,
                    into: cPtr
                )
            }
        }
        return out
    }

    /// Signed `int8 x int8 -> int32` dot product (ARMv8.2 `SDOT vdotq_s32` / AVX2 / scalar).
    public static func dotInt8Int8(_ a: [Int8], _ b: [Int8]) -> Int32 {
        precondition(a.count == b.count, "VectorMath.dotInt8Int8: dimension mismatch")
        let n = a.count
        guard n > 0 else { return 0 }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return 0 }
                return unsafe AemiKernels.dotInt8Int8(ba, bb, count: n)
            }
        }
    }

    /// Orthogonal Fast Walsh-Hadamard Transform in place (`v` must have power-of-2 length >= 2).
    /// Applies the unnormalized FWHT kernel and scales by `1 / sqrt(v.count)` so `||H v||_2 == ||v||_2`.
    public static func orthogonalFWHTInPlace(_ v: inout [Float]) {
        let n = v.count
        guard n >= 2, (n & (n - 1)) == 0 else { return }
        let invSqrt = 1.0 / Float(n).squareRoot()
        v.withUnsafeMutableBufferPointer { pv in
            guard let base = pv.baseAddress else { return }
            unsafe AemiKernels.fwhtFloat(base, count: n)
            unsafe AemiKernels.scaleFloat(into: base, from: base, count: n, by: invSqrt)
        }
    }

    /// RaBitQ 4-bit query bit-plane x 1-bit corpus inner-product batch scan (`queryPlanes.count == 4 * width`).
    public static func rabitqScan4(
        queryPlanes: [UInt8],
        corpus: [UInt8],
        width: Int,
        count: Int
    ) -> [UInt32] {
        guard count > 0, width > 0, queryPlanes.count >= 4 * width, corpus.count >= count * width else { return [] }
        var out = [UInt32](repeating: 0, count: count)
        queryPlanes.withUnsafeBufferPointer { qp in
            corpus.withUnsafeBufferPointer { cp in
                out.withUnsafeMutableBufferPointer { op in
                    guard let qb = qp.baseAddress, let cb = cp.baseAddress, let ob = op.baseAddress else { return }
                    unsafe AemiKernels.rabitqScan4(queryPlanes: qb, corpus: cb, width: width, count: count, into: ob)
                }
            }
        }
        return out
    }

    /// Computes per-row bit popcount for `count` packed binary codes of `width` bytes each.
    public static func rowPopcount(corpus: [UInt8], width: Int) -> [UInt16] {
        guard width > 0 else { return [] }
        let count = corpus.count / width
        guard count > 0 else { return [] }
        var out = [UInt16](repeating: 0, count: count)
        corpus.withUnsafeBufferPointer { cp in
            out.withUnsafeMutableBufferPointer { op in
                guard let cb = cp.baseAddress, let ob = op.baseAddress else { return }
                unsafe AemiKernels.rowPopcount(corpus: cb, width: width, count: count, into: ob)
            }
        }
        return out
    }
}
