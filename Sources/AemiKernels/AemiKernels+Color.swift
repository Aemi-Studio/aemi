internal import CAemiKernels

extension AemiKernels {
    /// Batch-converts `pixelCount` interleaved RGBA8 pixels (`rgba[0 ..< pixelCount * 4]`) into
    /// Björn Ottosson's OKLab color space in Structure-of-Arrays `Float` layout (`outL`, `outA`, `outB`),
    /// using a 256-entry exact sRGB→linear LUT + SIMD FMA + 2-iteration Halley cube root.
    @unsafe
    public static func rgba8ToOKLab(
        rgba: UnsafePointer<UInt8>,
        pixelCount: Int,
        outL: UnsafeMutablePointer<Float>,
        outA: UnsafeMutablePointer<Float>,
        outB: UnsafeMutablePointer<Float>
    ) {
        guard pixelCount > 0 else { return }
        unsafe aemi_rgba8_to_oklab_f32(rgba, pixelCount, outL, outA, outB)
    }

    /// Scalar reference oracle for ``rgba8ToOKLab(rgba:pixelCount:outL:outA:outB:)``.
    @unsafe
    public static func rgba8ToOKLabScalar(
        rgba: UnsafePointer<UInt8>,
        pixelCount: Int,
        outL: UnsafeMutablePointer<Float>,
        outA: UnsafeMutablePointer<Float>,
        outB: UnsafeMutablePointer<Float>
    ) {
        guard pixelCount > 0 else { return }
        unsafe aemi_rgba8_to_oklab_f32_scalar(rgba, pixelCount, outL, outA, outB)
    }
}
