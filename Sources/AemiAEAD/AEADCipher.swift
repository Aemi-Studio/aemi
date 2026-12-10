/// Static-dispatch protocol unifying authenticated encryption ciphers in `AemiAEAD`.
///
/// Designed for compile-time specialization (`<C: AEADCipher>`) rather than existential boxing so
/// TLS 1.3 and QUIC packet hot paths preserve zero-allocation performance while sharing one
/// verified cipher contract.
public protocol AEADCipher: Sendable {
    /// Pre-expanded, auto-zeroizing key type for this cipher.
    associatedtype Key: Sendable

    /// Exact key length in bytes (16 for AES-128-GCM, 32 for AES-256-GCM and ChaCha20-Poly1305).
    static var keyByteCount: Int { get }
    /// Exact nonce length in bytes (12 for all IETF/NIST AEAD ciphers here).
    static var nonceByteCount: Int { get }
    /// Exact authentication tag length in bytes (16).
    static var tagByteCount: Int { get }
    /// Maximum safe plaintext bytes per invocation (NIST SP 800-38D / RFC 8439).
    static var maxPlaintextBytes: UInt64 { get }
    /// Maximum safe AAD bytes per invocation.
    static var maxAADBytes: UInt64 { get }

    /// Constructs a validated, auto-zeroizing key from `rawKey`.
    static func makeKey(rawKey: [UInt8], backend: AEADBackend) throws(AEADError) -> Key

    /// Zero-allocation authenticated encryption into caller-owned `ciphertext` and `tag`.
    static func sealInto(
        key: Key,
        nonce: [UInt8],
        plaintext: [UInt8],
        aad: [UInt8],
        ciphertext: inout [UInt8],
        tag: inout [UInt8]
    ) throws(AEADError)

    /// Zero-allocation authenticated decryption into caller-owned `plaintext` (wipes on failure).
    static func openInto(
        key: Key,
        nonce: [UInt8],
        ciphertext: [UInt8],
        aad: [UInt8],
        tag: [UInt8],
        plaintext: inout [UInt8]
    ) throws(AEADError)
}

/// Concrete `AEADCipher` conformance for NIST SP 800-38D AES-128-GCM.
public enum AES128GCM: AEADCipher {
    public typealias Key = AESGCM.Key
    public static let keyByteCount = 16
    public static let nonceByteCount = 12
    public static let tagByteCount = 16
    public static let maxPlaintextBytes: UInt64 = 0x0000_000F_FFFF_FFE0
    public static let maxAADBytes: UInt64 = 0x1FFF_FFFF_FFFF_FFFF

    public static func makeKey(rawKey: [UInt8], backend: AEADBackend = .fastest) throws(AEADError) -> Key {
        guard rawKey.count == keyByteCount else {
            throw .invalidKeyLength(actual: rawKey.count)
        }
        return try AESGCM.Key(rawKey: rawKey, backend: backend)
    }

    @inline(__always)
    public static func sealInto(
        key: Key,
        nonce: [UInt8],
        plaintext: [UInt8],
        aad: [UInt8],
        ciphertext: inout [UInt8],
        tag: inout [UInt8]
    ) throws(AEADError) {
        try key.sealInto(
            nonce: nonce,
            plaintext: plaintext,
            aad: aad,
            ciphertext: &ciphertext,
            tag: &tag
        )
    }

    @inline(__always)
    public static func openInto(
        key: Key,
        nonce: [UInt8],
        ciphertext: [UInt8],
        aad: [UInt8],
        tag: [UInt8],
        plaintext: inout [UInt8]
    ) throws(AEADError) {
        try key.openInto(
            nonce: nonce,
            ciphertext: ciphertext,
            tag: tag,
            aad: aad,
            plaintext: &plaintext
        )
    }
}

/// Concrete `AEADCipher` conformance for NIST SP 800-38D AES-256-GCM.
public enum AES256GCM: AEADCipher {
    public typealias Key = AESGCM.Key
    public static let keyByteCount = 32
    public static let nonceByteCount = 12
    public static let tagByteCount = 16
    public static let maxPlaintextBytes: UInt64 = 0x0000_000F_FFFF_FFE0
    public static let maxAADBytes: UInt64 = 0x1FFF_FFFF_FFFF_FFFF

    public static func makeKey(rawKey: [UInt8], backend: AEADBackend = .fastest) throws(AEADError) -> Key {
        guard rawKey.count == keyByteCount else {
            throw .invalidKeyLength(actual: rawKey.count)
        }
        return try AESGCM.Key(rawKey: rawKey, backend: backend)
    }

    @inline(__always)
    public static func sealInto(
        key: Key,
        nonce: [UInt8],
        plaintext: [UInt8],
        aad: [UInt8],
        ciphertext: inout [UInt8],
        tag: inout [UInt8]
    ) throws(AEADError) {
        try key.sealInto(
            nonce: nonce,
            plaintext: plaintext,
            aad: aad,
            ciphertext: &ciphertext,
            tag: &tag
        )
    }

    @inline(__always)
    public static func openInto(
        key: Key,
        nonce: [UInt8],
        ciphertext: [UInt8],
        aad: [UInt8],
        tag: [UInt8],
        plaintext: inout [UInt8]
    ) throws(AEADError) {
        try key.openInto(
            nonce: nonce,
            ciphertext: ciphertext,
            tag: tag,
            aad: aad,
            plaintext: &plaintext
        )
    }
}

/// Concrete `AEADCipher` conformance for RFC 8439 ChaCha20-Poly1305.
public enum ChaCha20Poly1305Cipher: AEADCipher {
    public typealias Key = ChaCha20Poly1305.Key
    public static let keyByteCount = 32
    public static let nonceByteCount = 12
    public static let tagByteCount = 16
    public static let maxPlaintextBytes: UInt64 = 0x0000_003F_FFFF_FFC0
    public static let maxAADBytes: UInt64 = UInt64.max

    public static func makeKey(rawKey: [UInt8], backend: AEADBackend = .fastest) throws(AEADError) -> Key {
        try ChaCha20Poly1305.Key(rawKey: rawKey, backend: backend)
    }

    @inline(__always)
    public static func sealInto(
        key: Key,
        nonce: [UInt8],
        plaintext: [UInt8],
        aad: [UInt8],
        ciphertext: inout [UInt8],
        tag: inout [UInt8]
    ) throws(AEADError) {
        try key.sealInto(
            nonce: nonce,
            plaintext: plaintext,
            aad: aad,
            ciphertext: &ciphertext,
            tag: &tag
        )
    }

    @inline(__always)
    public static func openInto(
        key: Key,
        nonce: [UInt8],
        ciphertext: [UInt8],
        aad: [UInt8],
        tag: [UInt8],
        plaintext: inout [UInt8]
    ) throws(AEADError) {
        try key.openInto(
            nonce: nonce,
            ciphertext: ciphertext,
            tag: tag,
            aad: aad,
            plaintext: &plaintext
        )
    }
}
