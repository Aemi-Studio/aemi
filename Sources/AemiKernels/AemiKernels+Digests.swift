//
//  AemiKernels+Digests.swift
//  AemiKernels
//
//  Finalized, whole-buffer CRC-32 (IEEE) and Adler-32 for byte arrays: the seed, the final xor and the empty case
//  done once here, so callers stop repeating the unsafe-pointer wrapper around the raw update kernels.
//

extension AemiKernels {
    /// The finished IEEE 802.3 / zip / gzip / PNG CRC-32 of `bytes` (seed `0xFFFFFFFF`, final xor): `0` for no bytes,
    /// `0xCBF43926` for `"123456789"`.
    public static func crc32IEEE(of bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            return unsafe ~crc32IEEE(0xFFFF_FFFF, base, count: buffer.count)
        }
    }

    /// The RFC 1950 Adler-32 of `bytes` (seeded at 1): `1` for no bytes, `0x11E60398` for `"Wikipedia"`.
    public static func adler32(of bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 1 }
            return unsafe adler32Update(1, base: base, count: buffer.count)
        }
    }
}
