/// Failure reasons for FIPS 203 ML-KEM operations.
public enum MLKEMError: Error, Sendable, Equatable {
    /// Seed must be 64 bytes (`d || z`).
    case invalidSeedLength(expected: Int, actual: Int)
    /// Encapsulation randomness `m` must be 32 bytes.
    case invalidRandomnessLength(expected: Int, actual: Int)
    /// Encapsulation key length does not match the variant.
    case invalidEncapsulationKeyLength(expected: Int, actual: Int)
    /// Encapsulation key failed the FIPS 203 §7.2 modulus check (a 12-bit coefficient >= 3329).
    case invalidEncapsulationKey
    /// Decapsulation key length does not match the variant.
    case invalidDecapsulationKeyLength(expected: Int, actual: Int)
    /// Decapsulation key failed the FIPS 203 §7.3 hash or modulus check.
    case invalidDecapsulationKey
    /// Ciphertext length does not match the variant.
    case invalidCiphertextLength(expected: Int, actual: Int)
    /// Operating system CSPRNG failed to supply random bytes.
    case entropyUnavailable
}
