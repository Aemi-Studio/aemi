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
            return unsafe adf_dot_f32_scalar(a, b, count)
        }
        return unsafe adf_dot_f32(a, b, count)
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
            return unsafe adf_l2_norm_sq_f32_scalar(a, count)
        }
        return unsafe adf_l2_norm_sq_f32(a, count)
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
            unsafe adf_scale_f32_scalar(dst, src, count, scale)
        } else {
            unsafe adf_scale_f32(dst, src, count, scale)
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
            return unsafe adf_dot_i8_f32_scalar(query, quantized, count)
        }
        return unsafe adf_dot_i8_f32(query, quantized, count)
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
            unsafe adf_gram_f32_scalar(matrix, rowCount, dimensions, out)
        } else {
            unsafe adf_gram_f32(matrix, rowCount, dimensions, out)
        }
    }
}
