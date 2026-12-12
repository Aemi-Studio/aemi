internal import CAemiKernels

extension AemiKernels {
    /// Compiler-proof constant-time equality over two equal-length byte buffers.
    ///
    /// Delegates to `CAemiKernels/aemi_ct_memeq` (inline-asm barrier preventing LLVM `-O` branch lowering,
    /// Simon, Chisnall & Anderson, IEEE EuroS&P 2018). Returns `false` immediately on length mismatch.
    @inline(__always)
    public static func constantTimeEqual(
        _ lhs: UnsafePointer<UInt8>,
        _ rhs: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        guard count > 0 else { return true }
        return unsafe aemi_ct_memeq(lhs, rhs, count) != 0
    }

    /// Compiler-proof constant-time equality over two byte arrays.
    public static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        guard !lhs.isEmpty else { return true }
        return lhs.withUnsafeBufferPointer { lBuf in
            rhs.withUnsafeBufferPointer { rBuf in
                guard let lBase = lBuf.baseAddress, let rBase = rBuf.baseAddress else { return true }
                return unsafe aemi_ct_memeq(lBase, rBase, lhs.count) != 0
            }
        }
    }

    /// Compiler-proof memory zeroization (`memset_s` / `explicit_bzero` / volatile barrier).
    /// Prevents dead-store elimination from removing wipes of cryptographic keys or secrets.
    @inline(__always)
    public static func secureZero(_ base: UnsafeMutableRawPointer, count: Int) {
        guard count > 0 else { return }
        unsafe aemi_secure_zero(base, count)
    }

    /// Securely wipes every byte of `buffer` in place.
    public static func secureZero(_ buffer: inout [UInt8]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            unsafe aemi_secure_zero(base, raw.count)
        }
    }
}
