internal import CAemiMLKEM

/// FIPS 202 SHA-3 hash functions and SHAKE extendable-output functions backed by `CAemiMLKEM`.
public enum SHA3 {
    /// Computes the 32-byte SHA3-256 digest of `data`.
    public static func sha3_256(_ data: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                aemi_sha3_256(dst.baseAddress, src.baseAddress, src.count)
            }
        }
        return out
    }

    /// Computes the 64-byte SHA3-512 digest of `data`.
    public static func sha3_512(_ data: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 64)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                aemi_sha3_512(dst.baseAddress, src.baseAddress, src.count)
            }
        }
        return out
    }

    /// Computes `outputLength` bytes of SHAKE128(`data`).
    public static func shake128(_ data: [UInt8], outputLength: Int) -> [UInt8] {
        guard outputLength > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: outputLength)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                aemi_shake128(dst.baseAddress, dst.count, src.baseAddress, src.count)
            }
        }
        return out
    }

    /// Computes `outputLength` bytes of SHAKE256(`data`).
    public static func shake256(_ data: [UInt8], outputLength: Int) -> [UInt8] {
        guard outputLength > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: outputLength)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                aemi_shake256(dst.baseAddress, dst.count, src.baseAddress, src.count)
            }
        }
        return out
    }
}
