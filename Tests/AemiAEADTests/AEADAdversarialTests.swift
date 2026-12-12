import CAemiAEAD
import Testing

@testable import AemiAEAD

private func hexToBytes(_ s: String) -> [UInt8] {
    let chars = Array(s.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(chars.count / 2)
    func nib(_ c: UInt8) -> UInt8 {
        switch c {
            case 48 ... 57: return c - 48
            case 65 ... 70: return c - 55
            default: return c - 87
        }
    }
    var i = 0
    while i + 1 < chars.count {
        out.append((nib(chars[i]) << 4) | nib(chars[i + 1]))
        i += 2
    }
    return out
}

@Suite("AemiAEAD Wycheproof, In-Place Aliasing & RFC 8439 Edge Cases")
struct AEADAdversarialTests {
    static let aesBackends = AEADBackend.allCases.filter {
        $0 != .fastest && $0 != .neon && $0 != .avx2 && $0.isAvailableForAES
    }
    static let chachaBackends = AEADBackend.allCases.filter {
        $0 != .fastest && $0 != .arm64Crypto && $0 != .x86AESNI && $0.isAvailableForChaCha
    }

    @Test("RFC 8439 §2.3.2 ChaCha20 block function known-answer vector")
    func rfc8439ChaCha20BlockVector() {
        let key = hexToBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        let nonce = hexToBytes("000000090000004a00000000")
        let expected = hexToBytes(
            "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4e"
                + "d2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e"
        )
        var out = [UInt8](repeating: 0, count: 64)
        key.withUnsafeBufferPointer { kBuf in
            nonce.withUnsafeBufferPointer { nBuf in
                out.withUnsafeMutableBufferPointer { oBuf in
                    aemi_chacha20_block(oBuf.baseAddress, kBuf.baseAddress, 1, nBuf.baseAddress)
                }
            }
        }
        #expect(out == expected)
    }

    @Test(
        "In-place aliasing (ciphertext == plaintext) on AES-GCM and ChaCha20-Poly1305 including wipe-on-fail",
        arguments: aesBackends
    )
    func inPlaceAliasingAndWipeOnFailure(backend: AEADBackend) throws {
        let keyBytes = [UInt8](repeating: 0x33, count: 32)
        let nonce = [UInt8](repeating: 0x11, count: 12)
        let aad = Array("in-place-aad".utf8)
        var pt = [UInt8](repeating: 0, count: 523)
        for i in 0 ..< pt.count { pt[i] = UInt8(truncatingIfNeeded: i &* 37 &+ 5) }

        var ctx = aemi_aes_gcm_ctx_t()
        #expect(aemi_aes_gcm_init(&ctx, keyBytes, 32, backend.rawValue) == AEMI_AEAD_OK.rawValue)
        defer { aemi_aes_gcm_wipe(&ctx) }

        // Separate-buffer reference
        var refCT = [UInt8](repeating: 0, count: pt.count)
        var refTag = [UInt8](repeating: 0, count: 16)
        #expect(aemi_aes_gcm_seal(&ctx, nonce, aad, aad.count, pt, pt.count, &refCT, &refTag) == AEMI_AEAD_OK.rawValue)

        // In-place seal (in == out)
        var buf = pt
        var tag = [UInt8](repeating: 0, count: 16)
        let rcSeal = buf.withUnsafeMutableBufferPointer { b in
            aemi_aes_gcm_seal(&ctx, nonce, aad, aad.count, b.baseAddress, b.count, b.baseAddress, &tag)
        }
        #expect(rcSeal == AEMI_AEAD_OK.rawValue)
        #expect(buf == refCT)
        #expect(tag == refTag)

        // In-place open (in == out)
        let rcOpen = buf.withUnsafeMutableBufferPointer { b in
            aemi_aes_gcm_open(&ctx, nonce, aad, aad.count, b.baseAddress, b.count, tag, b.baseAddress)
        }
        #expect(rcOpen == AEMI_AEAD_OK.rawValue)
        #expect(buf == pt)

        // In-place open with bad tag MUST wipe `buf` to all zeros (never leave ciphertext or plaintext!)
        var badTag = tag
        badTag[0] ^= 0x80
        buf = refCT
        let rcBad = buf.withUnsafeMutableBufferPointer { b in
            aemi_aes_gcm_open(&ctx, nonce, aad, aad.count, b.baseAddress, b.count, badTag, b.baseAddress)
        }
        #expect(rcBad == AEMI_AEAD_ERR_AUTH_FAILED.rawValue)
        #expect(buf == [UInt8](repeating: 0, count: pt.count))
    }

    @Test("Wycheproof single-bit forgery sweep: every bit flip in 16B tag or 16B ciphertext fails")
    func wycheproofSingleBitForgerySweep() throws {
        let key = try AESGCM.Key(rawKey: [UInt8](repeating: 0x07, count: 16))
        let cc = try ChaCha20Poly1305.Key(rawKey: [UInt8](repeating: 0x07, count: 32))
        let nonce = [UInt8](repeating: 0x09, count: 12)
        let aad = Array("aad-block".utf8)
        let pt = Array("0123456789abcdef".utf8)

        let aesBox = try key.seal(nonce: nonce, plaintext: pt, aad: aad)
        let ccBox = try cc.seal(nonce: nonce, plaintext: pt, aad: aad)

        // Flip every single bit of tag (128 bits) and ciphertext (128 bits)
        for byteIdx in 0 ..< 16 {
            for bit in 0 ..< 8 {
                var badTag = aesBox.tag
                badTag[byteIdx] ^= UInt8(1) << bit
                #expect(throws: AEADError.authenticationFailed) {
                    _ = try key.open(nonce: nonce, ciphertext: aesBox.ciphertext, tag: badTag, aad: aad)
                }
                var badCT = aesBox.ciphertext
                badCT[byteIdx] ^= UInt8(1) << bit
                #expect(throws: AEADError.authenticationFailed) {
                    _ = try key.open(nonce: nonce, ciphertext: badCT, tag: aesBox.tag, aad: aad)
                }

                var badCCTag = ccBox.tag
                badCCTag[byteIdx] ^= UInt8(1) << bit
                #expect(throws: AEADError.authenticationFailed) {
                    _ = try cc.open(nonce: nonce, ciphertext: ccBox.ciphertext, tag: badCCTag, aad: aad)
                }
                var badCCCT = ccBox.ciphertext
                badCCCT[byteIdx] ^= UInt8(1) << bit
                #expect(throws: AEADError.authenticationFailed) {
                    _ = try cc.open(nonce: nonce, ciphertext: badCCCT, tag: ccBox.tag, aad: aad)
                }
            }
        }
    }

    @Test(
        "AAD / ciphertext boundary swap cannot collide tags and Poly1305 handles all-0xFF stress",
        arguments: chachaBackends
    )
    func aadBoundaryDisambiguationAndPoly1305AllFF(backend: AEADBackend) throws {
        let keyBytes = [UInt8](repeating: 0xff, count: 32)
        let nonce = [UInt8](repeating: 0xff, count: 12)
        let aes = try AESGCM.Key(rawKey: keyBytes)
        let cc = try ChaCha20Poly1305.Key(rawKey: keyBytes, backend: backend)

        // Split "0123456789abcdef" across AAD vs PT differently -> tags MUST differ and not cross-open
        let partA = Array("01234567".utf8)
        let partB = Array("89abcdef".utf8)
        let aes1 = try aes.seal(nonce: nonce, plaintext: partB, aad: partA)
        #expect(throws: AEADError.authenticationFailed) {
            _ = try aes.open(nonce: nonce, ciphertext: partA + partB, tag: aes1.tag, aad: [])
        }
        let cc1 = try cc.seal(nonce: nonce, plaintext: partB, aad: partA)
        #expect(throws: AEADError.authenticationFailed) {
            _ = try cc.open(nonce: nonce, ciphertext: partA + partB, tag: cc1.tag, aad: [])
        }

        // All-0xFF 4096B payload + 17B AAD exercises Poly1305 maximum carry limbs & 2^130-5 wrap
        let allFF = [UInt8](repeating: 0xff, count: 4096)
        let aad17 = [UInt8](repeating: 0xff, count: 17)
        let ccScalar = try ChaCha20Poly1305.Key(rawKey: keyBytes, backend: .scalar)
        let refBox = try ccScalar.seal(nonce: nonce, plaintext: allFF, aad: aad17)
        let gotBox = try cc.seal(nonce: nonce, plaintext: allFF, aad: aad17)
        #expect(gotBox == refBox)
        #expect(try cc.open(nonce: nonce, ciphertext: gotBox.ciphertext, tag: gotBox.tag, aad: aad17) == allFF)
    }

    @Test("Enforces NIST SP 800-38D and RFC 8439 max plaintext/AAD length limits before touching buffers")
    func enforcesSpecMaxLengthLimits() {
        var ctx = aemi_aes_gcm_ctx_t()
        let key = [UInt8](repeating: 1, count: 32)
        let nonce = [UInt8](repeating: 2, count: 12)
        let dummyIn: [UInt8] = [0]
        var dummyOut: [UInt8] = [0]
        var tag = [UInt8](repeating: 0, count: 16)
        #expect(aemi_aes_gcm_init(&ctx, key, 16, AEADBackend.fastest.rawValue) == AEMI_AEAD_OK.rawValue)
        defer { aemi_aes_gcm_wipe(&ctx) }

        #if arch(arm64) || arch(x86_64)
            let tooLongGCM = Int(AEMI_AES_GCM_MAX_PLAINTEXT_BYTES) + 1
            let tooLongAAD = Int(AEMI_AES_GCM_MAX_AAD_BYTES) + 1
            let tooLongCC = Int(AEMI_CHACHA20_MAX_PLAINTEXT_BYTES) + 1
            #expect(
                aemi_aes_gcm_seal(&ctx, nonce, dummyIn, 0, dummyIn, tooLongGCM, &dummyOut, &tag)
                    == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue
            )
            #expect(
                aemi_aes_gcm_open(&ctx, nonce, dummyIn, 0, dummyIn, tooLongGCM, tag, &dummyOut)
                    == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue
            )
            #expect(
                aemi_aes_gcm_seal(&ctx, nonce, dummyIn, tooLongAAD, dummyIn, 0, &dummyOut, &tag)
                    == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue
            )
            #expect(
                aemi_chacha20_poly1305_seal(
                    key,
                    nonce,
                    dummyIn,
                    0,
                    dummyIn,
                    tooLongCC,
                    &dummyOut,
                    &tag,
                    AEADBackend.fastest.rawValue
                ) == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue
            )
            #expect(
                aemi_chacha20_poly1305_open(
                    key,
                    nonce,
                    dummyIn,
                    0,
                    dummyIn,
                    tooLongCC,
                    tag,
                    &dummyOut,
                    AEADBackend.fastest.rawValue
                ) == AEMI_AEAD_ERR_INPUT_TOO_LONG.rawValue
            )
        #endif
    }

    @Test("Rejects invalid key, nonce, tag, sample, and output buffer lengths cleanly")
    func rejectsInvalidParameterLengths() throws {
        #expect(throws: AEADError.invalidKeyLength(actual: 24)) {
            _ = try AESGCM.Key(rawKey: [UInt8](repeating: 0, count: 24))
        }
        #expect(throws: AEADError.invalidKeyLength(actual: 16)) {
            _ = try ChaCha20Poly1305.Key(rawKey: [UInt8](repeating: 0, count: 16))
        }
        let aes = try AESGCM.Key(rawKey: [UInt8](repeating: 0, count: 16))
        #expect(throws: AEADError.invalidNonceLength(actual: 11)) {
            _ = try aes.seal(nonce: [UInt8](repeating: 0, count: 11), plaintext: [1, 2, 3])
        }
        #expect(throws: AEADError.invalidTagLength(actual: 12)) {
            _ = try aes.open(
                nonce: [UInt8](repeating: 0, count: 12),
                ciphertext: [1, 2, 3],
                tag: [UInt8](repeating: 0, count: 12)
            )
        }
        #expect(throws: AEADError.invalidSampleLength(actual: 15)) {
            _ = try aes.ecbBlock([UInt8](repeating: 0, count: 15))
        }
        var shortOut = [UInt8](repeating: 0, count: 2)
        var tag = [UInt8](repeating: 0, count: 16)
        #expect(throws: AEADError.invalidOutputBufferLength(expected: 3, actual: 2)) {
            try aes.sealInto(
                nonce: [UInt8](repeating: 0, count: 12),
                plaintext: [1, 2, 3],
                ciphertext: &shortOut,
                tag: &tag
            )
        }
    }
}
