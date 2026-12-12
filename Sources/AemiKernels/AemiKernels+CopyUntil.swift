internal import CAemiKernels

// swiftlint:disable:next extension_access_modifier
extension AemiKernels {
    /// Fused SIMD scan-and-copy: copies clean bytes from `src[0 ..< count]` into `dst` up to the
    /// first control byte (`< 0x20`) or any of `n0..n4`. Returns how many bytes were copied.
    /// - Precondition: `dst` has at least `count` writable bytes and does not overlap `src`.
    @unsafe
    // swiftlint:disable:next function_parameter_count
    public static func copyUntilControlOrAny(
        dst: UnsafeMutablePointer<UInt8>,
        src: UnsafePointer<UInt8>,
        count: Int,
        _ n0: UInt8,
        _ n1: UInt8,
        _ n2: UInt8,
        _ n3: UInt8,
        _ n4: UInt8,
        backend: Backend = .fastest
    ) -> Int {
        guard count > 0 else { return 0 }
        if case .scalar = backend {
            return unsafe aemi_copy_until_control_or_any5_scalar(dst, src, count, n0, n1, n2, n3, n4)
        }
        return unsafe aemi_copy_until_control_or_any5(dst, src, count, n0, n1, n2, n3, n4)
    }
}
