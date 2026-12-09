internal import CAemiAEAD

/// RFC 8439 ChaCha20-Poly1305 AEAD and RFC 9001 §5.4.4 ChaCha20 QUIC header protection.
public enum ChaCha20Poly1305 {
    /// Sealed ciphertext and 16-byte Poly1305 authentication tag.
    public struct SealedBox: Sendable, Equatable {
        public let ciphertext: [UInt8]
        public let tag: [UInt8]

        public init(ciphertext: [UInt8], tag: [UInt8]) {
            self.ciphertext = ciphertext
            self.tag = tag
        }
    }

    /// 32-byte ChaCha20-Poly1305 key; wipes its key material in `deinit`.
    public final class Key: @unchecked Sendable {
        private var raw: [UInt8]
        private let backend: AEADBackend

        /// The concrete backend selected for this key.
        public var resolvedBackend: AEADBackend { backend.resolvedForChaCha }

        public init(rawKey: [UInt8], backend: AEADBackend = .fastest) throws(AEADError) {
            guard rawKey.count == 32 else {
                throw .invalidKeyLength(actual: rawKey.count)
            }
            self.raw = rawKey
            self.backend = backend
        }

        deinit {
            raw.withUnsafeMutableBytes { buf in
                adf_aead_wipe(buf.baseAddress, buf.count)
            }
        }

        /// Computes the 5-byte RFC 9001 §5.4.4 QUIC header protection mask from a 16-byte sample.
        public func headerProtectionMask(_ sample: [UInt8]) throws(AEADError) -> [UInt8] {
            guard sample.count == 16 else {
                throw .invalidSampleLength(actual: sample.count)
            }
            let counter =
                UInt32(sample[0])
                | (UInt32(sample[1]) << 8)
                | (UInt32(sample[2]) << 16)
                | (UInt32(sample[3]) << 24)
            var block = [UInt8](repeating: 0, count: 64)
            defer {
                block.withUnsafeMutableBytes { buf in
                    adf_aead_wipe(buf.baseAddress, buf.count)
                }
            }
            raw.withUnsafeBufferPointer { keyBuf in
                sample.withUnsafeBufferPointer { sampBuf in
                    block.withUnsafeMutableBufferPointer { outBuf in
                        if let sampBase = sampBuf.baseAddress {
                            adf_chacha20_block(
                                outBuf.baseAddress,
                                keyBuf.baseAddress,
                                counter,
                                sampBase.advanced(by: 4)
                            )
                        }
                    }
                }
            }
            return Array(block[0 ..< 5])
        }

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
            let status = raw.withUnsafeBufferPointer { keyBuf in
                nonce.withUnsafeBufferPointer { nonceBuf in
                    aad.withUnsafeBufferPointer { aadBuf in
                        plaintext.withUnsafeBufferPointer { ptBuf in
                            ciphertext.withUnsafeMutableBufferPointer { ctBuf in
                                tag.withUnsafeMutableBufferPointer { tagBuf in
                                    adf_chacha20_poly1305_seal(
                                        keyBuf.baseAddress,
                                        nonceBuf.baseAddress,
                                        aadBuf.baseAddress,
                                        aadBuf.count,
                                        ptBuf.baseAddress,
                                        ptBuf.count,
                                        ctBuf.baseAddress,
                                        tagBuf.baseAddress,
                                        backend.rawValue
                                    )
                                }
                            }
                        }
                    }
                }
            }
            if status == ADF_AEAD_ERR_INPUT_TOO_LONG.rawValue {
                throw .inputTooLong
            }
            guard status == ADF_AEAD_OK.rawValue else {
                throw .authenticationFailed
            }
        }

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
            let status = raw.withUnsafeBufferPointer { keyBuf in
                nonce.withUnsafeBufferPointer { nonceBuf in
                    aad.withUnsafeBufferPointer { aadBuf in
                        ciphertext.withUnsafeBufferPointer { ctBuf in
                            tag.withUnsafeBufferPointer { tagBuf in
                                plaintext.withUnsafeMutableBufferPointer { ptBuf in
                                    adf_chacha20_poly1305_open(
                                        keyBuf.baseAddress,
                                        nonceBuf.baseAddress,
                                        aadBuf.baseAddress,
                                        aadBuf.count,
                                        ctBuf.baseAddress,
                                        ctBuf.count,
                                        tagBuf.baseAddress,
                                        ptBuf.baseAddress,
                                        backend.rawValue
                                    )
                                }
                            }
                        }
                    }
                }
            }
            if status == ADF_AEAD_ERR_INPUT_TOO_LONG.rawValue {
                throw .inputTooLong
            }
            guard status == ADF_AEAD_OK.rawValue else {
                throw .authenticationFailed
            }
        }
    }
}
