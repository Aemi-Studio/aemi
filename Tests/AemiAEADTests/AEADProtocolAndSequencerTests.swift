import AemiAEAD
import Testing

@Suite("AEADCipher protocol, XORNonceSequencer & RotatingKeyRing")
struct AEADProtocolAndSequencerTests {
    private func roundTrip<C: AEADCipher>(_: C.Type) throws {
        let keyBytes = [UInt8](repeating: 0x42, count: C.keyByteCount)
        let key = try C.makeKey(rawKey: keyBytes, backend: .fastest)
        let nonce = [UInt8](repeating: 0x11, count: C.nonceByteCount)
        let aad: [UInt8] = Array("header-aad".utf8)
        let plaintext: [UInt8] = Array("static-dispatch AEADCipher test payload".utf8)

        var ct = [UInt8](repeating: 0, count: plaintext.count)
        var tag = [UInt8](repeating: 0, count: C.tagByteCount)
        try C.sealInto(key: key, nonce: nonce, plaintext: plaintext, aad: aad, ciphertext: &ct, tag: &tag)

        var pt = [UInt8](repeating: 0, count: ct.count)
        try C.openInto(key: key, nonce: nonce, ciphertext: ct, aad: aad, tag: tag, plaintext: &pt)
        #expect(pt == plaintext)
    }

    @Test func `All concrete AEADCipher conformances round-trip through generic static dispatch`() throws {
        try roundTrip(AES128GCM.self)
        try roundTrip(AES256GCM.self)
        try roundTrip(ChaCha20Poly1305Cipher.self)
        #expect(AES128GCM.keyByteCount == 16)
        #expect(AES256GCM.keyByteCount == 32)
        #expect(ChaCha20Poly1305Cipher.keyByteCount == 32)
    }

    @Test func `XORNonceSequencer derives exact RFC 8446/9001 nonces, enforces limits, and redacts IV`() throws {
        var iv: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        var seq = try XORNonceSequencer(takingIV: &iv, sequenceLimit: 3, rotationMargin: 1)
        #expect(iv.isEmpty)
        #expect(String(describing: seq).contains("iv=redacted"))

        let n0 = try seq.nextNonce()
        #expect(n0 == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
        #expect(!seq.needsRotation)

        let n1 = try seq.nextNonce()
        #expect(n1 == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 10])  // 11 ^ 1 = 10
        #expect(seq.needsRotation)  // seq == 2 == limit(3) - margin(1)

        let n2 = try seq.nextNonce()
        #expect(n2 == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 9])  // 11 ^ 2 = 9
        #expect(seq.needsRotation)

        #expect(throws: XORNonceSequencerError.sequenceLimitReached) {
            _ = try seq.nextNonce()
        }
    }

    @Test func `RotatingKeyRing activates new keys, preserves bounded retired keys, and opens in order`() {
        let ring0 = RotatingKeyRing(active: "k1")
        let ring1 = ring0.rotated(activating: "k2", maxRetired: 2)
        let ring2 = ring1.rotated(activating: "k3", maxRetired: 2)
        let ring3 = ring2.rotated(activating: "k4", maxRetired: 2)

        #expect(ring3.active == "k4")
        #expect(ring3.retired == ["k3", "k2"])
        #expect(ring3.matchesAny { $0 == "k2" })
        #expect(!ring3.matchesAny { $0 == "k1" })
        #expect(ring3.openFirst { $0 == "k3" ? 42 : nil } == 42)
        #expect(RotatingKeyRing<String>(keys: []) == nil)
    }
}
