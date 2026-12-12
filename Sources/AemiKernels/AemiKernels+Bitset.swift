internal import CAemiKernels

extension AemiKernels {
    /// Computes `dst[i] = a[i] & b[i]` for `0 ..< count` and returns the total popcount of `dst`
    /// in one SIMD pass (ARM64 NEON / x86-64 AVX2 / scalar).
    @unsafe
    public static func bitsetAndPopcount(
        dst: UnsafeMutablePointer<UInt64>,
        a: UnsafePointer<UInt64>,
        b: UnsafePointer<UInt64>,
        count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        return unsafe aemi_bitset_and_popcnt_u64(dst, a, b, count)
    }

    /// Scalar reference oracle for ``bitsetAndPopcount(dst:a:b:count:)``.
    @unsafe
    public static func bitsetAndPopcountScalar(
        dst: UnsafeMutablePointer<UInt64>,
        a: UnsafePointer<UInt64>,
        b: UnsafePointer<UInt64>,
        count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        return unsafe aemi_bitset_and_popcnt_u64_scalar(dst, a, b, count)
    }

    /// Computes `dst[i] = a[i] | b[i]` for `0 ..< count` and returns the total popcount of `dst`
    /// in one SIMD pass (ARM64 NEON / x86-64 AVX2 / scalar).
    @unsafe
    public static func bitsetOrPopcount(
        dst: UnsafeMutablePointer<UInt64>,
        a: UnsafePointer<UInt64>,
        b: UnsafePointer<UInt64>,
        count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        return unsafe aemi_bitset_or_popcnt_u64(dst, a, b, count)
    }

    /// Scalar reference oracle for ``bitsetOrPopcount(dst:a:b:count:)``.
    @unsafe
    public static func bitsetOrPopcountScalar(
        dst: UnsafeMutablePointer<UInt64>,
        a: UnsafePointer<UInt64>,
        b: UnsafePointer<UInt64>,
        count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        return unsafe aemi_bitset_or_popcnt_u64_scalar(dst, a, b, count)
    }
}
