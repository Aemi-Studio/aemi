internal import CAemiAEAD

/// NIST SP 800-38D AES-128-GCM and AES-256-GCM plus RFC 9001 §5.4.3 AES-ECB header protection.
///
/// Pre-expands the round keys and GHASH `H^1..H^4` powers once in ``Key``, avoiding per-packet key
/// expansion and Swift generic boxing on TLS 1.3 and QUIC hot paths. All secret key schedules are
/// wiped when ``Key`` is deallocated.
/// @fc:proof realizes smt2:aead_counter_length_bounds
public enum AESGCM {
    /// @fc:proof realizes smt2:isValidAESKeyLength
    /// @fc:spec ensures: implies(result, count == 16 || count == 32)
    /// @fc:spec ensures: implies(count != 16 && count != 32, !result)
    public static func isValidAESKeyLength(_ count: Int) -> Bool {
        count == 16 || count == 32
    }
    /// Sealed ciphertext and 16-byte authentication tag.
    public struct SealedBox: Sendable, Equatable {
        public let ciphertext: [UInt8]
        public let tag: [UInt8]

        public init(ciphertext: [UInt8], tag: [UInt8]) {
            self.ciphertext = ciphertext
            self.tag = tag
        }
    }

    /// Pre-expanded, immutable AES-128 or AES-256 key schedule with GHASH powers; wipes on `deinit`.
    public final class Key: @unchecked Sendable, CustomStringConvertible,
        CustomDebugStringConvertible
    {
        private var ctx = aemi_aes_gcm_ctx_t()

        /// Redacted textual description (never exposes expanded AES round keys).
        public var description: String { "<AESGCM.Key redacted>" }

        /// Redacted debug description (never exposes expanded AES round keys).
        public var debugDescription: String { description }

        /// The concrete backend selected for this key.
        public var resolvedBackend: AEADBackend {
            AEADBackend(rawValue: ctx.resolved_backend) ?? .scalar
        }

        /// Expands a 16-byte (AES-128) or 32-byte (AES-256) key.
        public init(rawKey: [UInt8], backend: AEADBackend = .fastest) throws(AEADError) {
            guard rawKey.count == 16 || rawKey.count == 32 else {
                throw .invalidKeyLength(actual: rawKey.count)
            }
            let status = rawKey.withUnsafeBufferPointer { keyBuf in
                aemi_aes_gcm_init(&ctx, keyBuf.baseAddress, keyBuf.count, backend.rawValue)
            }
            guard status == AEMI_AEAD_OK.rawValue else {
                aemi_aes_gcm_wipe(&ctx)
                throw .invalidKeyLength(actual: rawKey.count)
            }
        }

        deinit {
            aemi_aes_gcm_wipe(&ctx)
        }

        /// Encrypts one 16-byte sample block with AES-ECB (RFC 9001 §5.4.3 QUIC header protection).
        public func ecbBlock(_ sample: [UInt8]) throws(AEADError) -> [UInt8] {
            guard sample.count == 16 else {
                throw .invalidSampleLength(actual: sample.count)
            }
            var out = [UInt8](repeating: 0, count: 16)
            sample.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    aemi_aes_ecb_block(&ctx, dst.baseAddress, src.baseAddress)
                }
            }
            return out
        }

        /// Authenticates and encrypts `plaintext` with 12-byte `nonce` and optional `aad`.
        public func seal(
            nonce: [UInt8],
            plaintext: [UInt8],
            aad: [UInt8] = []
        ) throws(AEADError) -> SealedBox {
            var ciphertext = [UInt8](repeating: 0, count: plaintext.count)
            var tag = [UInt8](repeating: 0, count: 16)
            try sealInto(
                nonce: nonce,
                plaintext: plaintext,
                aad: aad,
                ciphertext: &ciphertext,
                tag: &tag
            )
            return SealedBox(ciphertext: ciphertext, tag: tag)
        }

        /// Zero-allocation seal writing into caller-owned `ciphertext` (`plaintext.count` bytes) and `tag` (16 bytes).
        public func sealInto(
            nonce: [UInt8],
            plaintext: [UInt8],
            aad: [UInt8] = [],
            ciphertext: inout [UInt8],
            tag: inout [UInt8]
        ) throws(AEADError) {
            guard nonce.count == 12 else { throw .invalidNonceLength(actual: nonce.count) }
            guard ciphertext.count == plaintext.count else {
                throw .invalidOutputBufferLength(expected: plaintext.count, actual: ciphertext.count)
            }
            guard tag.count == 16 else { throw .invalidTagLength(actual: tag.count) }
            let status = nonce.withUnsafeBufferPointer { nonceBuf in
                aad.withUnsafeBufferPointer { aadBuf in
                    plaintext.withUnsafeBufferPointer { ptBuf in
                        ciphertext.withUnsafeMutableBufferPointer { ctBuf in
                            tag.withUnsafeMutableBufferPointer { tagBuf in
                                aemi_aes_gcm_seal(
                                    &ctx,
                                    nonceBuf.baseAddress,
                                    aadBuf.baseAddress,
                                    aadBuf.count,
                                    ptBuf.baseAddress,
                                    ptBuf.count,
                                    ctBuf.baseAddress,
                                    tagBuf.baseAddress
                                )
                            }
                        }
                    }
                }
            }
            if status == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue {
                throw .inputTooLong
            }
            guard status == AEMI_AEAD_OK.rawValue else {
                throw .authenticationFailed
            }
        }

        /// Verifies `tag` and decrypts `ciphertext` with 12-byte `nonce` and optional `aad`.
        public func open(
            nonce: [UInt8],
            ciphertext: [UInt8],
            tag: [UInt8],
            aad: [UInt8] = []
        ) throws(AEADError) -> [UInt8] {
            var plaintext = [UInt8](repeating: 0, count: ciphertext.count)
            try openInto(
                nonce: nonce,
                ciphertext: ciphertext,
                tag: tag,
                aad: aad,
                plaintext: &plaintext
            )
            return plaintext
        }

        /// Zero-allocation open writing into caller-owned `plaintext`; wipes `plaintext` on authentication failure.
        public func openInto(
            nonce: [UInt8],
            ciphertext: [UInt8],
            tag: [UInt8],
            aad: [UInt8] = [],
            plaintext: inout [UInt8]
        ) throws(AEADError) {
            guard nonce.count == 12 else { throw .invalidNonceLength(actual: nonce.count) }
            guard tag.count == 16 else { throw .invalidTagLength(actual: tag.count) }
            guard plaintext.count == ciphertext.count else {
                throw .invalidOutputBufferLength(expected: ciphertext.count, actual: plaintext.count)
            }
            let status = nonce.withUnsafeBufferPointer { nonceBuf in
                aad.withUnsafeBufferPointer { aadBuf in
                    ciphertext.withUnsafeBufferPointer { ctBuf in
                        tag.withUnsafeBufferPointer { tagBuf in
                            plaintext.withUnsafeMutableBufferPointer { ptBuf in
                                aemi_aes_gcm_open(
                                    &ctx,
                                    nonceBuf.baseAddress,
                                    aadBuf.baseAddress,
                                    aadBuf.count,
                                    ctBuf.baseAddress,
                                    ctBuf.count,
                                    tagBuf.baseAddress,
                                    ptBuf.baseAddress
                                )
                            }
                        }
                    }
                }
            }
            if status == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue {
                throw .inputTooLong
            }
            guard status == AEMI_AEAD_OK.rawValue else {
                throw .authenticationFailed
            }
        }
    }
}
