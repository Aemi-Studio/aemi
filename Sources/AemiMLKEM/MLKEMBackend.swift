internal import CAemiMLKEM

/// Which kernel implementation runs for ML-KEM and Keccak. A backend this CPU lacks resolves to
/// the fastest supported backend below it.
public enum MLKEMBackend: Int32, Sendable, CaseIterable {
    /// The fastest implementation this CPU supports (NEON+SHA3 on Apple Silicon, AVX2 on x86-64).
    case fastest = 0
    /// Portable C11 scalar reference (differential oracle).
    case scalar = 1
    /// ARM64 NEON 8-lane polynomial arithmetic with scalar Keccak.
    case neon = 2
    /// ARM64 NEON 8-lane polynomial arithmetic with 2-way hardware SHA-3 Keccak.
    case neonSHA3 = 3
    /// x86-64 AVX2 16-lane polynomial arithmetic with 4-way parallel Keccak.
    case avx2 = 4

    /// The concrete backend that executes when this backend is requested.
    public var resolved: MLKEMBackend {
        MLKEMBackend(rawValue: aemi_mlkem_resolve(rawValue)) ?? .scalar
    }

    /// Whether this CPU executes this backend directly rather than falling back.
    public var isAvailable: Bool { self == .fastest || resolved == self }
}
