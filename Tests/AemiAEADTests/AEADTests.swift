import CAemiAEAD
import Testing

@testable import AemiAEAD

#if canImport(CryptoKit)
    import CryptoKit
#endif

private func fromHex(_ s: String) -> [UInt8] {
    let chars = Array(s.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(chars.count / 2)
    func nibble(_ c: UInt8) -> UInt8 {
        switch c {
            case 48 ... 57: return c - 48
            case 65 ... 70: return c - 55
            default: return c - 87
        }
    }
    var i = 0
    while i + 1 < chars.count {
        out.append((nibble(chars[i]) << 4) | nibble(chars[i + 1]))
        i += 2
    }
    return out
}

private func patternBytes(count: Int, mul: Int, add: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: count)
    for i in 0 ..< count {
        out[i] = UInt8(truncatingIfNeeded: i &* mul &+ add)
    }
    return out
}

@Suite("AemiAEAD Known-Answer, Parity, Security & Differential Oracle")
struct AEADTests {
    static let aesBackends = AEADBackend.allCases.filter {
        $0 != .fastest && $0 != .neon && $0 != .avx2 && $0.isAvailableForAES
    }
    static let chachaBackends = AEADBackend.allCases.filter {
        $0 != .fastest && $0 != .arm64Crypto && $0 != .x86AESNI && $0.isAvailableForChaCha
    }

    @Test("NIST SP 800-38D AES-128-GCM and AES-256-GCM known-answer vectors", arguments: aesBackends)
    func nistAesGcmVectors(backend: AEADBackend) throws {
        // Test Case 1: AES-128-GCM, empty PT & AAD
        do {
            let key = try AESGCM.Key(rawKey: [UInt8](repeating: 0, count: 16), backend: backend)
            let box = try key.seal(nonce: [UInt8](repeating: 0, count: 12), plaintext: [], aad: [])
            #expect(box.ciphertext.isEmpty)
            #expect(box.tag == fromHex("58e2fccefa7e3061367f1d57a4e7455a"))
            #expect(try key.open(nonce: [UInt8](repeating: 0, count: 12), ciphertext: [], tag: box.tag).isEmpty)
        }
        // Test Case 3: AES-128-GCM, 64-byte PT
        do {
            let k = fromHex("feffe9928665731c6d6a8f9467308308")
            let iv = fromHex("cafebabefacedbaddecaf888")
            let pt = fromHex(
                "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                    + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255"
            )
            let expectedCT = fromHex(
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
                    + "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985"
            )
            let expectedTag = fromHex("4d5c2af327cd64a62cf35abd2ba6fab4")
            let key = try AESGCM.Key(rawKey: k, backend: backend)
            let box = try key.seal(nonce: iv, plaintext: pt, aad: [])
            #expect(box.ciphertext == expectedCT)
            #expect(box.tag == expectedTag)
            #expect(try key.open(nonce: iv, ciphertext: box.ciphertext, tag: box.tag) == pt)
        }
        // Test Case 4: AES-128-GCM, 60-byte PT + 20-byte AAD
        do {
            let k = fromHex("feffe9928665731c6d6a8f9467308308")
            let iv = fromHex("cafebabefacedbaddecaf888")
            let aad = fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
            let pt = fromHex(
                "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                    + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
            )
            let expectedCT = fromHex(
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
                    + "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091"
            )
            let expectedTag = fromHex("5bc94fbc3221a5db94fae95ae7121a47")
            let key = try AESGCM.Key(rawKey: k, backend: backend)
            let box = try key.seal(nonce: iv, plaintext: pt, aad: aad)
            #expect(box.ciphertext == expectedCT)
            #expect(box.tag == expectedTag)
            #expect(try key.open(nonce: iv, ciphertext: box.ciphertext, tag: box.tag, aad: aad) == pt)
        }
        // Test Case 16: AES-256-GCM, 60-byte PT + 20-byte AAD
        do {
            let k = fromHex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
            let iv = fromHex("cafebabefacedbaddecaf888")
            let aad = fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
            let pt = fromHex(
                "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                    + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
            )
            let expectedCT = fromHex(
                "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                    + "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"
            )
            let expectedTag = fromHex("76fc6ece0f4e1768cddf8853bb2d551b")
            let key = try AESGCM.Key(rawKey: k, backend: backend)
            let box = try key.seal(nonce: iv, plaintext: pt, aad: aad)
            #expect(box.ciphertext == expectedCT)
            #expect(box.tag == expectedTag)
            #expect(try key.open(nonce: iv, ciphertext: box.ciphertext, tag: box.tag, aad: aad) == pt)
        }
        // RFC 9001 Appendix A.2 QUIC Initial Header Protection AES-128-ECB vector
        do {
            let hpKey = fromHex("9f50449e04a0e810283a1e9933adedd2")
            let sample = fromHex("d1b1c98dd7689fb8ec11d242b123dc9b")
            let key = try AESGCM.Key(rawKey: hpKey, backend: backend)
            let mask = try key.ecbBlock(sample)
            #expect(Array(mask[0 ..< 5]) == fromHex("437b9aec36"))
        }
    }

    @Test("RFC 8439 §2.8.2 ChaCha20-Poly1305 known-answer vector", arguments: chachaBackends)
    func rfc8439ChaChaPolyVector(backend: AEADBackend) throws {
        let keyBytes = fromHex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
        let nonce = fromHex("070000004041424344454647")
        let aad = fromHex("50515253c0c1c2c3c4c5c6c7")
        let pt = Array(
            "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
                .utf8
        )
        let expectedCT = fromHex(
            "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6"
                + "3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36"
                + "92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
                + "3ff4def08e4b7a9de576d26586cec64b6116"
        )
        let expectedTag = fromHex("1ae10b594f09e26a7e902ecbd0600691")

        let key = try ChaCha20Poly1305.Key(rawKey: keyBytes, backend: backend)
        let box = try key.seal(nonce: nonce, plaintext: pt, aad: aad)
        #expect(box.ciphertext == expectedCT)
        #expect(box.tag == expectedTag)
        #expect(try key.open(nonce: nonce, ciphertext: box.ciphertext, tag: box.tag, aad: aad) == pt)
    }

    @Test("AES-GCM backend parity across all block/4-block boundary lengths", arguments: aesBackends, [16, 32])
    func aesBackendParityAllBoundaries(backend: AEADBackend, keyLen: Int) throws {
        let rawKey = patternBytes(count: keyLen, mul: 29, add: 11)
        let nonce = patternBytes(count: 12, mul: 17, add: 3)
        let refKey = try AESGCM.Key(rawKey: rawKey, backend: .scalar)
        let gotKey = try AESGCM.Key(rawKey: rawKey, backend: backend)

        let ptLengths: [Int] = [0, 1, 15, 16, 17, 31, 32, 48, 63, 64, 65, 127, 128, 129, 255, 256, 257, 1200, 4096]
        let aadLengths: [Int] = [0, 1, 15, 16, 17, 63, 64, 65]
        for ptLen in ptLengths {
            let pt = patternBytes(count: ptLen, mul: 37, add: ptLen)
            for aadLen in aadLengths {
                let aad = patternBytes(count: aadLen, mul: 53, add: aadLen)
                let refBox = try refKey.seal(nonce: nonce, plaintext: pt, aad: aad)
                let gotBox = try gotKey.seal(nonce: nonce, plaintext: pt, aad: aad)
                #expect(gotBox == refBox)
                let opened = try gotKey.open(nonce: nonce, ciphertext: gotBox.ciphertext, tag: gotBox.tag, aad: aad)
                #expect(opened == pt)
            }
        }
    }

    @Test("ChaCha20-Poly1305 backend parity across 4-block/8-block boundaries", arguments: chachaBackends)
    func chachaBackendParityAllBoundaries(backend: AEADBackend) throws {
        let rawKey = patternBytes(count: 32, mul: 41, add: 5)
        let nonce = patternBytes(count: 12, mul: 19, add: 7)
        let refKey = try ChaCha20Poly1305.Key(rawKey: rawKey, backend: .scalar)
        let gotKey = try ChaCha20Poly1305.Key(rawKey: rawKey, backend: backend)

        let ptLengths: [Int] = [0, 1, 15, 16, 63, 64, 65, 255, 256, 257, 511, 512, 513, 1200, 4096]
        for ptLen in ptLengths {
            let pt = patternBytes(count: ptLen, mul: 31, add: ptLen)
            let aad = patternBytes(count: ptLen % 71, mul: 13, add: 0)
            let refBox = try refKey.seal(nonce: nonce, plaintext: pt, aad: aad)
            let gotBox = try gotKey.seal(nonce: nonce, plaintext: pt, aad: aad)
            #expect(gotBox == refBox)
            let opened = try gotKey.open(nonce: nonce, ciphertext: gotBox.ciphertext, tag: gotBox.tag, aad: aad)
            #expect(opened == pt)
        }
    }

    @Test("Tampered tag, ciphertext, or AAD fails authentication and wipes plaintext buffer")
    func tamperRejectsAndWipesPlaintext() throws {
        let keyBytes = (0 ..< 32).map { UInt8($0 + 1) }
        let nonce = (0 ..< 12).map { UInt8($0 + 10) }
        let aad = Array("header".utf8)
        let pt = Array("top-secret-payload-bytes-0123456789abcdef".utf8)

        let aes = try AESGCM.Key(rawKey: keyBytes)
        let aesBox = try aes.seal(nonce: nonce, plaintext: pt, aad: aad)
        var out = [UInt8](repeating: 0xaa, count: pt.count)
        var badTag = aesBox.tag
        badTag[15] ^= 0x01
        #expect(throws: AEADError.authenticationFailed) {
            try aes.openInto(nonce: nonce, ciphertext: aesBox.ciphertext, tag: badTag, aad: aad, plaintext: &out)
        }
        #expect(out == [UInt8](repeating: 0, count: pt.count))

        var badCT = aesBox.ciphertext
        badCT[7] ^= 0x80
        out = [UInt8](repeating: 0xbb, count: pt.count)
        #expect(throws: AEADError.authenticationFailed) {
            try aes.openInto(nonce: nonce, ciphertext: badCT, tag: aesBox.tag, aad: aad, plaintext: &out)
        }
        #expect(out == [UInt8](repeating: 0, count: pt.count))

        let chacha = try ChaCha20Poly1305.Key(rawKey: keyBytes)
        let ccBox = try chacha.seal(nonce: nonce, plaintext: pt, aad: aad)
        out = [UInt8](repeating: 0xcc, count: pt.count)
        #expect(throws: AEADError.authenticationFailed) {
            try chacha.openInto(
                nonce: nonce,
                ciphertext: ccBox.ciphertext,
                tag: ccBox.tag,
                aad: Array("HEADER".utf8),
                plaintext: &out
            )
        }
        #expect(out == [UInt8](repeating: 0, count: pt.count))
    }

    #if canImport(CryptoKit)
        @Test("Live differential oracle vs Apple CryptoKit AES-GCM (128/256) and ChaChaPoly")
        func differentialAgainstCryptoKit() throws {
            var rng: UInt64 = 0xfeed_face_dead_beef
            func nextByte() -> UInt8 {
                rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return UInt8(truncatingIfNeeded: rng >> 56)
            }
            func randBytes(_ n: Int) -> [UInt8] { (0 ..< n).map { _ in nextByte() } }

            for round in 0 ..< 60 {
                let ptLen = (round * 137) % 4100
                let aadLen = (round * 29) % 193
                let pt = randBytes(ptLen)
                let aad = randBytes(aadLen)
                let nonce = randBytes(12)
                let keyLen = (round % 2 == 0) ? 16 : 32
                let keyRaw = randBytes(keyLen)

                // AES-GCM
                let aemiAES = try AESGCM.Key(rawKey: keyRaw)
                let aemiBox = try aemiAES.seal(nonce: nonce, plaintext: pt, aad: aad)
                let ckKey = SymmetricKey(data: keyRaw)
                let ckNonce = try AES.GCM.Nonce(data: nonce)
                let ckBox = try AES.GCM.seal(pt, using: ckKey, nonce: ckNonce, authenticating: aad)
                #expect(aemiBox.ciphertext == Array(ckBox.ciphertext))
                #expect(aemiBox.tag == Array(ckBox.tag))
                let ckOpened = try AES.GCM.open(
                    try AES.GCM.SealedBox(nonce: ckNonce, ciphertext: aemiBox.ciphertext, tag: aemiBox.tag),
                    using: ckKey,
                    authenticating: aad
                )
                #expect(Array(ckOpened) == pt)

                // ChaCha20-Poly1305
                let ccKeyRaw = randBytes(32)
                let aemiCC = try ChaCha20Poly1305.Key(rawKey: ccKeyRaw)
                let aemiCCBox = try aemiCC.seal(nonce: nonce, plaintext: pt, aad: aad)
                let ckCCNonce = try ChaChaPoly.Nonce(data: nonce)
                let ckCCBox = try ChaChaPoly.seal(
                    pt,
                    using: SymmetricKey(data: ccKeyRaw),
                    nonce: ckCCNonce,
                    authenticating: aad
                )
                #expect(aemiCCBox.ciphertext == Array(ckCCBox.ciphertext))
                #expect(aemiCCBox.tag == Array(ckCCBox.tag))
            }
        }
    #endif
}
