import Testing

@testable import AemiMLKEM

#if canImport(CryptoKit)
    import CryptoKit
#endif

private func makeBytes(count: Int, mul: Int, add: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: count)
    for i in 0 ..< count {
        out[i] = UInt8(truncatingIfNeeded: i &* mul &+ add)
    }
    return out
}

@Suite("FIPS 203 ML-KEM Validation & Differential Oracle")
struct MLKEMInteropTests {
    @Test(
        "Random KeyGen, Encaps, Decaps, and implicit rejection succeed for all variants",
        arguments: MLKEM.Variant.allCases
    )
    func randomRoundTripAllVariants(variant: MLKEM.Variant) throws {
        let dk = try MLKEM.DecapsulationKey(variant: variant)
        let reloaded = try MLKEM.DecapsulationKey(variant: variant, rawRepresentation: dk.rawRepresentation)
        #expect(reloaded.encapsulationKey == dk.encapsulationKey)

        let enc = try dk.encapsulationKey.encapsulate()
        let dec = try reloaded.decapsulate(enc.ciphertext)
        #expect(dec == enc.sharedSecret)

        var badCT = enc.ciphertext
        badCT[0] ^= 0x80
        let rejected = try reloaded.decapsulate(badCT)
        #expect(rejected.count == 32)
        #expect(rejected != enc.sharedSecret)
    }

    @Test(
        "FIPS 203 §7.2 rejects encapsulation key with non-canonical 12-bit coefficient >= 3329",
        arguments: MLKEM.Variant.allCases
    )
    func rejectsNonCanonicalEncapsulationKey(variant: MLKEM.Variant) throws {
        let dk = try MLKEM.DecapsulationKey(variant: variant)
        var badEK = dk.encapsulationKey.rawRepresentation
        // Set first 12-bit coefficient to 3329 (0x0D01 -> byte 0 = 0x01, low nibble of byte 1 = 0x0D).
        badEK[0] = 0x01
        badEK[1] = (badEK[1] & 0xf0) | 0x0d
        #expect(throws: MLKEMError.invalidEncapsulationKey) {
            _ = try MLKEM.EncapsulationKey(variant: variant, rawRepresentation: badEK)
        }
    }

    @Test("FIPS 203 §7.3 rejects decapsulation key with corrupted H(ek)", arguments: MLKEM.Variant.allCases)
    func rejectsCorruptedDecapsulationKeyHash(variant: MLKEM.Variant) throws {
        let dk = try MLKEM.DecapsulationKey(variant: variant)
        var badDK = dk.rawRepresentation
        let hashOffset = badDK.count - 64
        badDK[hashOffset] ^= 0x01
        #expect(throws: MLKEMError.invalidDecapsulationKey) {
            _ = try MLKEM.DecapsulationKey(variant: variant, rawRepresentation: badDK)
        }
    }

    #if canImport(CryptoKit)
        @Test("Differential oracle vs Apple CryptoKit MLKEM768 (KeyGen, cross-encap/decap, implicit rejection)")
        func differentialAgainstCryptoKitMLKEM768() throws {
            guard #available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *) else {
                return
            }
            for round in 0 ..< 25 {
                let seed = makeBytes(count: 64, mul: 19, add: round &* 73 &+ 3)
                let ckPriv = try CryptoKit.MLKEM768.PrivateKey(seedRepresentation: seed, publicKey: nil)
                let aemiPriv = try MLKEM.DecapsulationKey(variant: .mlkem768, seed: seed)

                // 1. Deterministic KeyGen public key MUST match byte-for-byte!
                let ckEK = Array(ckPriv.publicKey.rawRepresentation)
                #expect(aemiPriv.encapsulationKey.rawRepresentation == ckEK)

                // 2. CryptoKit encapsulates -> AemiMLKEM decapsulates!
                let ckEnc = try ckPriv.publicKey.encapsulate()
                let aemiSS = try aemiPriv.decapsulate(Array(ckEnc.encapsulated))
                let ckSS = ckEnc.sharedSecret.withUnsafeBytes { Array($0) }
                #expect(aemiSS == ckSS)

                // 3. AemiMLKEM encapsulates -> CryptoKit decapsulates!
                let aemiEnc = try aemiPriv.encapsulationKey.encapsulate()
                let ckDec = try ckPriv.decapsulate(aemiEnc.ciphertext)
                let ckDecBytes = ckDec.withUnsafeBytes { Array($0) }
                #expect(aemiEnc.sharedSecret == ckDecBytes)

                // 4. Tampered ciphertext implicit rejection MUST match byte-for-byte!
                var tampered = aemiEnc.ciphertext
                tampered[(round * 41) % tampered.count] ^= 0x5a
                let aemiRej = try aemiPriv.decapsulate(tampered)
                let ckRej = try ckPriv.decapsulate(tampered).withUnsafeBytes { Array($0) }
                #expect(aemiRej == ckRej)
                #expect(aemiRej != aemiEnc.sharedSecret)
            }
        }

        @Test("Differential oracle vs Apple CryptoKit MLKEM1024 (KeyGen, cross-encap/decap, implicit rejection)")
        func differentialAgainstCryptoKitMLKEM1024() throws {
            guard #available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *) else {
                return
            }
            for round in 0 ..< 25 {
                let seed = makeBytes(count: 64, mul: 29, add: round &* 97 &+ 11)
                let ckPriv = try CryptoKit.MLKEM1024.PrivateKey(seedRepresentation: seed, publicKey: nil)
                let aemiPriv = try MLKEM.DecapsulationKey(variant: .mlkem1024, seed: seed)

                let ckEK = Array(ckPriv.publicKey.rawRepresentation)
                #expect(aemiPriv.encapsulationKey.rawRepresentation == ckEK)

                let ckEnc = try ckPriv.publicKey.encapsulate()
                let aemiSS = try aemiPriv.decapsulate(Array(ckEnc.encapsulated))
                let ckSS = ckEnc.sharedSecret.withUnsafeBytes { Array($0) }
                #expect(aemiSS == ckSS)

                let aemiEnc = try aemiPriv.encapsulationKey.encapsulate()
                let ckDec = try ckPriv.decapsulate(aemiEnc.ciphertext).withUnsafeBytes { Array($0) }
                #expect(aemiEnc.sharedSecret == ckDec)

                var tampered = aemiEnc.ciphertext
                tampered[(round * 53) % tampered.count] ^= 0xa5
                let aemiRej = try aemiPriv.decapsulate(tampered)
                let ckRej = try ckPriv.decapsulate(tampered).withUnsafeBytes { Array($0) }
                #expect(aemiRej == ckRej)
                #expect(aemiRej != aemiEnc.sharedSecret)
            }
        }
    #endif
}
