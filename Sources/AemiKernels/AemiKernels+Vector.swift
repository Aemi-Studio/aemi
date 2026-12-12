//
//  AemiKernels+Vector.swift
//  AemiKernels
//
//  Runtime-dispatched SIMD kernels for dense embedding vector math (single-precision dot product,
//  squared L2 norm, scalar scaling, mixed int8*f32 dot product, and symmetric Gram matrix A * A^T).
//  Dispatches via CAemiCPU across arm64 NEON, x86-64 AVX2+FMA / SSE2, and scalar reference fallbacks.
//  Embedded-Swift-compatible and Foundation/Accelerate-free (portable to Linux arm64 & x86-64).
//

internal import CAemiKernels

extension AemiKernels {
    /// Single-precision dot product `Σ a[i] * b[i]` over `count` elements.
    ///
    /// Owner/bounds: the caller owns `a[0 ..< count]` and `b[0 ..< count]` for reading for the call.
    /// `.scalar` forces the reference loop.
    public static func dotFloat(
        _ a: UnsafePointer<Float>,
        _ b: UnsafePointer<Float>,
        count: Int,
        backend: Backend = .fastest
    ) -> Float {
        guard count > 0 else { return 0 }
        if case .scalar = backend {
            return unsafe aemi_dot_f32_scalar(a, b, count)
        }
        return unsafe aemi_dot_f32(a, b, count)
    }

    /// Single-precision squared L2 norm `Σ a[i]^2` over `count` elements.
    ///
    /// Owner/bounds: the caller owns `a[0 ..< count]` for reading for the call.
    public static func l2NormSquaredFloat(
        _ a: UnsafePointer<Float>,
        count: Int,
        backend: Backend = .fastest
    ) -> Float {
        guard count > 0 else { return 0 }
        if case .scalar = backend {
            return unsafe aemi_l2_norm_sq_f32_scalar(a, count)
        }
        return unsafe aemi_l2_norm_sq_f32(a, count)
    }

    /// Scales `src[0 ..< count]` by `scale` into `dst[0 ..< count]`.
    /// `dst == src` (in-place) is supported; any other overlap traps.
    ///
    /// Owner/bounds: the caller owns `dst[0 ..< count]` for writing and `src[0 ..< count]` for reading.
    public static func scaleFloat(
        into dst: UnsafeMutablePointer<Float>,
        from src: UnsafePointer<Float>,
        count: Int,
        by scale: Float,
        backend: Backend = .fastest
    ) {
        guard count > 0 else { return }
        let byteCount = count * MemoryLayout<Float>.stride
        let shared = unsafe overlaps(
            UnsafeRawPointer(dst).assumingMemoryBound(to: UInt8.self),
            byteCount,
            UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self),
            byteCount
        )
        let sameBuffer = unsafe UnsafePointer(dst) == src
        precondition(!shared || sameBuffer, "scaleFloat: dst and src overlap without being the same buffer")
        if case .scalar = backend {
            unsafe aemi_scale_f32_scalar(dst, src, count, scale)
        } else {
            unsafe aemi_scale_f32(dst, src, count, scale)
        }
    }

    /// Mixed-precision dot product `Σ query[i] * Float(quantized[i])` over `count` elements.
    ///
    /// Owner/bounds: the caller owns `query[0 ..< count]` and `quantized[0 ..< count]` for reading.
    public static func dotInt8Float(
        query: UnsafePointer<Float>,
        quantized: UnsafePointer<Int8>,
        count: Int,
        backend: Backend = .fastest
    ) -> Float {
        guard count > 0 else { return 0 }
        if case .scalar = backend {
            return unsafe aemi_dot_i8_f32_scalar(query, quantized, count)
        }
        return unsafe aemi_dot_i8_f32(query, quantized, count)
    }

    /// Symmetric Gram matrix `out = matrix * matrix^T` for row-major `matrix` of shape `rowCount x dimensions`.
    /// Writes `rowCount * rowCount` single-precision values to `out`.
    ///
    /// Owner/bounds: caller owns `matrix[0 ..< rowCount * dimensions]` for reading and
    /// `out[0 ..< rowCount * rowCount]` for writing; the two buffers must not overlap.
    public static func gramMatrixFloat(
        matrix: UnsafePointer<Float>,
        rowCount: Int,
        dimensions: Int,
        into out: UnsafeMutablePointer<Float>,
        backend: Backend = .fastest
    ) {
        guard rowCount > 0 else { return }
        let inBytes = rowCount * dimensions * MemoryLayout<Float>.stride
        let outBytes = rowCount * rowCount * MemoryLayout<Float>.stride
        if inBytes > 0 {
            let shared = unsafe overlaps(
                UnsafeRawPointer(out).assumingMemoryBound(to: UInt8.self),
                outBytes,
                UnsafeRawPointer(matrix).assumingMemoryBound(to: UInt8.self),
                inBytes
            )
            precondition(!shared, "gramMatrixFloat: out and matrix must not overlap")
        }
        if case .scalar = backend {
            unsafe aemi_gram_f32_scalar(matrix, rowCount, dimensions, out)
        } else {
            unsafe aemi_gram_f32(matrix, rowCount, dimensions, out)
        }
    }

    /// Signed `int8 x int8 -> int32` dot product (ARMv8.2 `SDOT vdotq_s32` / AVX2 / scalar).
    public static func dotInt8Int8(
        _ a: UnsafePointer<Int8>,
        _ b: UnsafePointer<Int8>,
        count: Int,
        backend: Backend = .fastest
    ) -> Int32 {
        guard count > 0 else { return 0 }
        if case .scalar = backend {
            return unsafe aemi_dot_i8_i8_scalar(a, b, count)
        }
        return unsafe aemi_dot_i8_i8(a, b, count)
    }

    /// In-place unnormalized Fast Walsh-Hadamard Transform for power-of-2 `count >= 2` (NEON / SSE2 / scalar).
    /// Scale by `1 / sqrt(Float(count))` for an orthogonal rotation (RaBitQ).
    public static func fwhtFloat(
        _ data: UnsafeMutablePointer<Float>,
        count: Int,
        backend: Backend = .fastest
    ) {
        guard count >= 2, (count & (count - 1)) == 0 else { return }
        if case .scalar = backend {
            unsafe aemi_fwht_f32_scalar(data, count)
        } else {
            unsafe aemi_fwht_f32(data, count)
        }
    }

    /// RaBitQ 4-bit query bit-plane x 1-bit corpus inner-product batch scan (Gao & Long, SIGMOD 2024/2025).
    /// `queryPlanes` has `4 * width` bytes; `corpus` has `count * width` bytes; writes `count` exact sums into `out`.
    public static func rabitqScan4(
        queryPlanes: UnsafePointer<UInt8>,
        corpus: UnsafePointer<UInt8>,
        width: Int,
        count: Int,
        into out: UnsafeMutablePointer<UInt32>,
        backend: Backend = .fastest
    ) {
        guard count > 0, width > 0 else { return }
        if case .scalar = backend {
            unsafe aemi_rabitq_scan4_scalar(queryPlanes, corpus, width, count, out)
        } else {
            unsafe aemi_rabitq_scan4(queryPlanes, corpus, width, count, out)
        }
    }

    /// Computes per-row bit popcount for `count` packed binary codes of `width` bytes each into `out[0..<count]`.
    public static func rowPopcount(
        corpus: UnsafePointer<UInt8>,
        width: Int,
        count: Int,
        into out: UnsafeMutablePointer<UInt16>,
        backend: Backend = .fastest
    ) {
        guard count > 0, width > 0 else { return }
        if case .scalar = backend {
            unsafe aemi_row_popcount_scalar(corpus, width, count, out)
        } else {
            unsafe aemi_row_popcount(corpus, width, count, out)
        }
    }

    /// Vectorized RFC 1950 §2.2 Adler-32 update (NEON / AVX2 / SSSE3 / scalar), seeded at 1 for empty input.
    public static func adler32Update(
        _ adler: UInt32,
        base: UnsafePointer<UInt8>,
        count: Int,
        backend: Backend = .fastest
    ) -> UInt32 {
        guard count > 0 else { return adler }
        if case .scalar = backend {
            return unsafe aemi_adler32_update_scalar(adler, base, count)
        }
        return unsafe aemi_adler32_update(adler, base, count)
    }

    /// Mode for `csvStage1`.
    public enum CSVStage1Mode: Sendable {
        /// Emit all quotes, delimiters, CR, and LF (matches `SIMDScanner.scanStructural`).
        case allStructural
        /// Emit only delimiters, CR, and LF outside quoted fields (64-bit prefix-XOR over quotes).
        case unquotedOnly

        var rawFlags: UInt32 {
            switch self {
                case .allStructural: AEMI_CSV_ALL_STRUCTURAL
                case .unquotedOnly: AEMI_CSV_UNQUOTED_ONLY
            }
        }
    }

    /// 64-byte SIMD Stage-1 structural indexer for RFC 4180 CSV (NEON / AVX2 / SSE2 / scalar).
    /// Writes `base + i` offsets into `out[0 ..< capacity]`, updates `inQuote` (0 or 1), and returns `(written, consumed)`.
    public static func csvStage1(
        base: UnsafePointer<UInt8>,
        count: Int,
        delimiter: UInt8,
        quote: UInt8 = 0x22,
        mode: CSVStage1Mode = .allStructural,
        offsetBase: UInt32 = 0,
        into out: UnsafeMutablePointer<UInt32>,
        capacity: Int,
        inQuote: inout UInt8,
        backend: Backend = .fastest
    ) -> (written: Int, consumed: Int) {
        guard count > 0, capacity > 0 else { return (0, 0) }
        var consumed = 0
        let written: Int
        if case .scalar = backend {
            written = unsafe aemi_csv_stage1_scalar(
                base,
                count,
                delimiter,
                quote,
                mode.rawFlags,
                offsetBase,
                out,
                capacity,
                &inQuote,
                &consumed
            )
        } else {
            written = unsafe aemi_csv_stage1(
                base,
                count,
                delimiter,
                quote,
                mode.rawFlags,
                offsetBase,
                out,
                capacity,
                &inQuote,
                &consumed
            )
        }
        return (written, consumed)
    }

    /// 16-way SwissTable SIMD control-byte match mask (NEON / SSE2 / scalar): bit `i` is 1 iff `ctrl[i] == tag`.
    @inline(__always)
    public static func swissMatch16(
        _ ctrl: UnsafePointer<UInt8>,
        tag: UInt8,
        backend: Backend = .fastest
    ) -> UInt16 {
        if case .scalar = backend {
            return unsafe aemi_swiss_match16_scalar(ctrl, tag)
        }
        return unsafe aemi_swiss_match16(ctrl, tag)
    }
}
