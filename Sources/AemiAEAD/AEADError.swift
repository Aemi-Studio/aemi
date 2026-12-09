/// Failure reasons for AEAD operations.
public enum AEADError: Error, Sendable, Equatable {
    /// Key length must be 16 or 32 bytes for AES-GCM, or 32 bytes for ChaCha20-Poly1305.
    case invalidKeyLength(actual: Int)
    /// Nonce length must be 12 bytes.
    case invalidNonceLength(actual: Int)
    /// Authentication tag length must be 16 bytes.
    case invalidTagLength(actual: Int)
    /// Sample length must be 16 bytes for header protection mask generation.
    case invalidSampleLength(actual: Int)
    /// Output buffer length does not match input length.
    case invalidOutputBufferLength(expected: Int, actual: Int)
    /// Authentication tag verification failed; any plaintext output buffer has been wiped.
    case authenticationFailed
    /// Plaintext or AAD exceeds the NIST SP 800-38D / RFC 8439 counter or length-encoding limit.
    case inputTooLong
}
