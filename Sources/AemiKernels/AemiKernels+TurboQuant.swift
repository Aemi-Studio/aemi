//
//  AemiKernels+TurboQuant.swift
//  AemiKernels
//
//  Runtime-dispatched SIMD primitives for TurboQuant / Extended RaBitQ vector quantization:
//  bit-exact radix-8 block-WHT, bounds-checked permute+scale gather, 2-bit/4-bit nibble-LUT
//  and ARMv8.6 i8mm SMMLA blocked scorers, masked 1-bit sign-plane scanner, and f32 rescorer.
//

internal import CAemiKernels

extension AemiKernels {
    /// Borrowed view of a 32-vector blocked TurboQuant corpus (sequential or `vm8` layout).
    @unsafe
    public struct TurboQuantCorpus: ~Copyable {
        public let blockedCodes: UnsafePointer<UInt8>
        public let vectorScales: UnsafePointer<Float>
        public let groupCount: Int
        public let vectorCount: Int
        public let mask: UnsafePointer<UInt64>?

        public init(
            blockedCodes: UnsafePointer<UInt8>,
            vectorScales: UnsafePointer<Float>,
            groupCount: Int,
            vectorCount: Int,
            mask: UnsafePointer<UInt64>? = nil
        ) {
            unsafe self.blockedCodes = blockedCodes
            unsafe self.vectorScales = vectorScales
            unsafe self.groupCount = groupCount
            unsafe self.vectorCount = vectorCount
            unsafe self.mask = mask
        }
    }

    /// Quantized uint8 nibble-LUT query payload for 4-bit or 2-bit blocked scoring.
    @unsafe
    public struct TurboQuantLUTQuery: ~Copyable {
        public let luts: UnsafePointer<UInt8>
        public let scale: Float
        public let bias: Float

        public init(luts: UnsafePointer<UInt8>, scale: Float, bias: Float) {
            unsafe self.luts = luts
            unsafe self.scale = scale
            unsafe self.bias = bias
        }
    }

    /// Int8 query + centroid table payload for ARMv8.6 `i8mm` `SMMLA` 4-bit scoring over `vm8` codes.
    @unsafe
    public struct TurboQuantSMMLAQuery: ~Copyable {
        public let centroidsInt8: UnsafePointer<Int8>
        public let queryEvenInt8: UnsafePointer<Int8>
        public let queryOddInt8: UnsafePointer<Int8>
        public let queryScale: Float

        public init(
            centroidsInt8: UnsafePointer<Int8>,
            queryEvenInt8: UnsafePointer<Int8>,
            queryOddInt8: UnsafePointer<Int8>,
            queryScale: Float
        ) {
            unsafe self.centroidsInt8 = centroidsInt8
            unsafe self.queryEvenInt8 = queryEvenInt8
            unsafe self.queryOddInt8 = queryOddInt8
            unsafe self.queryScale = queryScale
        }
    }

    /// Float32 exact shortlist rescore query payload.
    @unsafe
    public struct TurboQuantRescoreQuery: ~Copyable {
        public let rotatedQuery: UnsafePointer<Float>
        public let centroids: UnsafePointer<Float>
        public let bits: UInt32
        public let isVM8: Bool

        public init(
            rotatedQuery: UnsafePointer<Float>,
            centroids: UnsafePointer<Float>,
            bits: UInt32,
            isVM8: Bool
        ) {
            unsafe self.rotatedQuery = rotatedQuery
            unsafe self.centroids = centroids
            unsafe self.bits = bits
            unsafe self.isVM8 = isVM8
        }
    }

    /// `true` when the active CPU supports ARMv8.6 `i8mm` (`SMMLA`) instructions.
    public static var hasI8MM: Bool {
        aemi_tq_has_i8mm() != 0
    }

    /// Bit-exact normalized Walsh-Hadamard transform over one power-of-2 block (`block >= 8`),
    /// multiplying every lane by `invSqrtBlock`.
    @unsafe
    public static func whtBlockFloat(
        _ data: UnsafeMutablePointer<Float>,
        block: Int,
        invSqrtBlock: Float,
        backend: Backend = .fastest
    ) {
        guard block >= 8, (block & (block - 1)) == 0 else { return }
        if case .scalar = backend {
            unsafe aemi_wht_block_f32_scalar(data, block, invSqrtBlock)
        } else {
            unsafe aemi_wht_block_f32(data, block, invSqrtBlock)
        }
    }

    /// Bounds-checked permutation gather (`dst[i] = src[perm[i]]`, optionally scaled by `invScale` and `signs[i]`).
    /// Returns `true` on success, `false` if any `perm[i] >= count` or required pointers are missing.
    @unsafe
    public static func permuteScaleFloat(
        from src: UnsafePointer<Float>,
        permutation perm: UnsafePointer<UInt32>,
        signs: UnsafePointer<Float>?,
        scale: (invScale: Float, mode: UInt32) = (1, 0),
        into dst: UnsafeMutablePointer<Float>,
        count: Int,
        backend: Backend = .fastest
    ) -> Bool {
        guard count > 0 else { return true }
        let bytes = count * MemoryLayout<Float>.stride
        let shared = unsafe overlaps(
            UnsafeRawPointer(dst).assumingMemoryBound(to: UInt8.self),
            bytes,
            UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self),
            bytes
        )
        precondition(!shared, "permuteScaleFloat: dst and src must not overlap")
        let rc: Int32
        if case .scalar = backend {
            rc = unsafe aemi_permute_scale_f32_scalar(src, perm, signs, scale.invScale, dst, count, scale.mode)
        } else {
            rc = unsafe aemi_permute_scale_f32(src, perm, signs, scale.invScale, dst, count, scale.mode)
        }
        return rc == 0
    }

    /// Converts 32-vector sequential blocked codes into `vm8` layout (256-byte units for `SMMLA`) in place.
    @unsafe
    public static func turboQuantSeqToVM8(
        _ blocked: UnsafeMutablePointer<UInt8>,
        blockCount: Int,
        groupCount: Int
    ) {
        guard blockCount > 0, groupCount > 0, groupCount % 8 == 0 else { return }
        unsafe aemi_tq_seq_to_vm8(blocked, blockCount, groupCount)
    }

    /// Inverse of ``turboQuantSeqToVM8(_:blockCount:groupCount:)`` in place.
    @unsafe
    public static func turboQuantVM8ToSeq(
        _ blocked: UnsafeMutablePointer<UInt8>,
        blockCount: Int,
        groupCount: Int
    ) {
        guard blockCount > 0, groupCount > 0, groupCount % 8 == 0 else { return }
        unsafe aemi_tq_vm8_to_seq(blocked, blockCount, groupCount)
    }

    /// Scores 4-bit TurboQuant vectors in sequential 32-vector blocked layout via uint8 nibble LUTs.
    @unsafe
    public static func turboQuantScoreU4LUT(
        corpus: borrowing TurboQuantCorpus,
        query: borrowing TurboQuantLUTQuery,
        into out: UnsafeMutablePointer<Float>,
        backend: Backend = .fastest
    ) {
        let vc = unsafe corpus.vectorCount
        let gc = unsafe corpus.groupCount
        guard vc > 0, gc > 0 else { return }
        if case .scalar = backend {
            unsafe aemi_tq_score_u4_lut_scalar(
                corpus.blockedCodes,
                query.luts,
                gc,
                query.scale,
                query.bias,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        } else {
            unsafe aemi_tq_score_u4_lut(
                corpus.blockedCodes,
                query.luts,
                gc,
                query.scale,
                query.bias,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        }
    }

    /// Scores 4-bit TurboQuant vectors in `vm8` layout via ARMv8.6 `i8mm` `SMMLA` (with scalar fallback).
    @unsafe
    public static func turboQuantScoreU4SMMLA(
        corpus: borrowing TurboQuantCorpus,
        query: borrowing TurboQuantSMMLAQuery,
        into out: UnsafeMutablePointer<Float>,
        backend: Backend = .fastest
    ) {
        let vc = unsafe corpus.vectorCount
        let gc = unsafe corpus.groupCount
        guard vc > 0, gc > 0, gc % 8 == 0 else { return }
        if case .scalar = backend {
            unsafe aemi_tq_score_u4_smmla_scalar(
                corpus.blockedCodes,
                query.centroidsInt8,
                query.queryEvenInt8,
                query.queryOddInt8,
                gc,
                query.queryScale,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        } else {
            unsafe aemi_tq_score_u4_smmla(
                corpus.blockedCodes,
                query.centroidsInt8,
                query.queryEvenInt8,
                query.queryOddInt8,
                gc,
                query.queryScale,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        }
    }

    /// Scores TWO queries simultaneously against 4-bit `vm8` codes in one memory sweep via ARMv8.6 `i8mm` `SMMLA`.
    @unsafe
    public static func turboQuantScoreU4SMMLABatch2(
        corpus: borrowing TurboQuantCorpus,
        query0: borrowing TurboQuantSMMLAQuery,
        query1: borrowing TurboQuantSMMLAQuery,
        out0: UnsafeMutablePointer<Float>,
        out1: UnsafeMutablePointer<Float>,
        backend: Backend = .fastest
    ) {
        let vc = unsafe corpus.vectorCount
        let gc = unsafe corpus.groupCount
        guard vc > 0, gc > 0, gc % 8 == 0 else { return }
        if case .scalar = backend {
            unsafe aemi_tq_score_u4_smmla_batch2_scalar(
                corpus.blockedCodes,
                query0.centroidsInt8,
                query0.queryEvenInt8,
                query0.queryOddInt8,
                query0.queryScale,
                query1.queryEvenInt8,
                query1.queryOddInt8,
                query1.queryScale,
                gc,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out0,
                out1
            )
        } else {
            unsafe aemi_tq_score_u4_smmla_batch2(
                corpus.blockedCodes,
                query0.centroidsInt8,
                query0.queryEvenInt8,
                query0.queryOddInt8,
                query0.queryScale,
                query1.queryEvenInt8,
                query1.queryOddInt8,
                query1.queryScale,
                gc,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out0,
                out1
            )
        }
    }

    /// Scores 2-bit TurboQuant vectors in sequential 32-vector blocked layout via uint8 pair-nibble LUTs.
    @unsafe
    public static func turboQuantScoreU2LUT(
        corpus: borrowing TurboQuantCorpus,
        query: borrowing TurboQuantLUTQuery,
        into out: UnsafeMutablePointer<Float>,
        backend: Backend = .fastest
    ) {
        let vc = unsafe corpus.vectorCount
        let gc = unsafe corpus.groupCount
        guard vc > 0, gc > 0 else { return }
        if case .scalar = backend {
            unsafe aemi_tq_score_u2_lut_scalar(
                corpus.blockedCodes,
                query.luts,
                gc,
                query.scale,
                query.bias,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        } else {
            unsafe aemi_tq_score_u2_lut(
                corpus.blockedCodes,
                query.luts,
                gc,
                query.scale,
                query.bias,
                corpus.vectorScales,
                vc,
                corpus.mask,
                out
            )
        }
    }

    /// Masked 1-bit MSB sign-plane scan (4-bit query planes x 1-bit signs) with 64-vector `u64` mask block skipping.
    @unsafe
    public static func turboQuantScanSign1(
        queryPlanes: UnsafePointer<UInt8>,
        signCorpus: UnsafePointer<UInt8>,
        geometry: (byteWidth: Int, vectorCount: Int),
        mask: UnsafePointer<UInt64>? = nil,
        into out: UnsafeMutablePointer<UInt32>,
        backend: Backend = .fastest
    ) {
        guard geometry.vectorCount > 0, geometry.byteWidth > 0 else { return }
        if case .scalar = backend {
            unsafe aemi_tq_scan_sign1_scalar(
                queryPlanes,
                signCorpus,
                geometry.byteWidth,
                geometry.vectorCount,
                mask,
                out
            )
        } else {
            unsafe aemi_tq_scan_sign1(
                queryPlanes,
                signCorpus,
                geometry.byteWidth,
                geometry.vectorCount,
                mask,
                out
            )
        }
    }

    /// Exact float32 shortlist rescoring for 4-bit (seq or `vm8`) or 2-bit (seq) candidate indices.
    @unsafe
    public static func turboQuantRescoreFloat(
        corpus: borrowing TurboQuantCorpus,
        query: borrowing TurboQuantRescoreQuery,
        candidates: UnsafePointer<UInt32>,
        candidateCount: Int,
        into out: UnsafeMutablePointer<Float>
    ) {
        let vc = unsafe corpus.vectorCount
        let gc = unsafe corpus.groupCount
        guard candidateCount > 0, gc > 0 else { return }
        unsafe aemi_tq_rescore_f32(
            corpus.blockedCodes,
            gc,
            query.bits,
            query.isVM8 ? 1 : 0,
            query.rotatedQuery,
            query.centroids,
            corpus.vectorScales,
            vc,
            candidates,
            candidateCount,
            out
        )
    }
}
