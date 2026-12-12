internal import CAemiAEAD

/// Which kernel implementation executes for AES-GCM and ChaCha20-Poly1305.
public enum AEADBackend: Int32, Sendable, CaseIterable {
    /// Fastest backend supported by this CPU (ARM64 AES+PMULL/NEON or x86-64 AES-NI+PCLMUL/AVX2).
    case fastest = 0
    /// Constant-time C11 scalar reference (zero S-box lookup tables, differential oracle).
    case scalar = 1
    /// ARM64 hardware FEAT_AES + FEAT_PMULL.
    case arm64Crypto = 2
    /// x86-64 hardware AES-NI + PCLMULQDQ.
    case x86AESNI = 3
    /// ARM64 NEON 4-block parallel ChaCha20.
    case neon = 4
    /// x86-64 AVX2 8-block parallel ChaCha20.
    case avx2 = 5

    /// Concrete AES-GCM backend that runs when this backend is requested.
    public var resolvedForAES: AEADBackend {
        AEADBackend(rawValue: aemi_aead_resolve_aes(rawValue)) ?? .scalar
    }

    /// Concrete ChaCha20-Poly1305 backend that runs when this backend is requested.
    public var resolvedForChaCha: AEADBackend {
        AEADBackend(rawValue: aemi_aead_resolve_chacha(rawValue)) ?? .scalar
    }

    /// Whether this CPU executes this backend directly for AES-GCM.
    public var isAvailableForAES: Bool { self == .fastest || resolvedForAES == self }

    /// Whether this CPU executes this backend directly for ChaCha20-Poly1305.
    public var isAvailableForChaCha: Bool { self == .fastest || resolvedForChaCha == self }
}
