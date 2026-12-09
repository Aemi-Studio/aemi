import CAemiMLKEM
import Testing

@testable import AemiMLKEM

private func hexLower(_ bytes: [UInt8]) -> String {
    let table: [UInt8] = Array("0123456789abcdef".utf8)
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count * 2)
    for b in bytes {
        out.append(table[Int(b >> 4)])
        out.append(table[Int(b & 0x0f)])
    }
    return String(decoding: out, as: UTF8.self)
}

@Suite("ML-KEM Independent FIPS 203 KATs & Adversarial Inputs")
struct MLKEMAdversarialTests {
    static let backends = MLKEMBackend.allCases.filter { $0 != .fastest && $0.isAvailable }

    private struct KATVector: Sendable {
        let variant: MLKEM.Variant
        let seed: [UInt8]
        let coins: [UInt8]
        let ekSHA3: String
        let dkSHA3: String
        let ctSHA3: String
        let sharedSecretHex: String
        let rejectedSecretHex: String
    }

    private static var independentVectors: [KATVector] {
        let zSeed = [UInt8](repeating: 0, count: 64)
        let zCoins = [UInt8](repeating: 0, count: 32)
        var sSeed = [UInt8](repeating: 0, count: 64)
        for i in 0 ..< 64 { sSeed[i] = UInt8(i) }
        var sCoins = [UInt8](repeating: 0, count: 32)
        for i in 0 ..< 32 { sCoins[i] = UInt8(i) }

        return [
            KATVector(
                variant: .mlkem512,
                seed: zSeed,
                coins: zCoins,
                ekSHA3: "e5bd1b37a75e0f092974e846e8c37c45487d60739f99351719a5394723262b3b",
                dkSHA3: "c4d6b5ebc673f958555366a0e7f6f4849fac965157fd4e334d107460b3f3ef5d",
                ctSHA3: "d1bfd1b75d50a1f77351142f19cfce270d0a5fca1a131e00a9299a3abafbdd54",
                sharedSecretHex: "4ad53a06b29f12568421a552c08195b58673c82f870cc1ccd65a08e4325feb27",
                rejectedSecretHex: "949660a24da1e98e71b57266070a0c51b32429d170a3164e4b41e0de1349cd75"
            ),
            KATVector(
                variant: .mlkem512,
                seed: sSeed,
                coins: sCoins,
                ekSHA3: "82f101ff648063b376e2bb6c5b7455f655a50c2feadade150efa0e0e6f365aea",
                dkSHA3: "0bd3f5df01098ac9c29d687c7f1bd0588a5573feeef8f1e3b4573fa7f6ab57c8",
                ctSHA3: "1f2682f2bb7100c860810461f8dd84a6edbf35347d293fe59c526e12265fee59",
                sharedSecretHex: "40a832e418f10e1000bda5faef8f682e85039dc6572dad28e436b65021031b6f",
                rejectedSecretHex: "237613cd21e778aef215c907c6fd1fd6f6333303275e0fb132b6ec78b3f81fa4"
            ),
            KATVector(
                variant: .mlkem768,
                seed: zSeed,
                coins: zCoins,
                ekSHA3: "07f81a8b0e266a3ee92d3a63cdae5cff921905544c9dd797a849e1d054180eca",
                dkSHA3: "b476cca5af51be72dd16e096491931b4c7c2236772d3a091d6cff0287e83c70b",
                ctSHA3: "458a9896b26a4cba613b45288e09d89f688d69f181d4f11e3c486057fb3066ac",
                sharedSecretHex: "b4d29cd55bab43e16554b74b9098cdfce583996c968bcd2cfd1ad9455e351fbf",
                rejectedSecretHex: "48bd302115c9ec6fbf24885b7e3d1bbbd2c8f57072d1f0e2479828451742fd55"
            ),
            KATVector(
                variant: .mlkem768,
                seed: sSeed,
                coins: sCoins,
                ekSHA3: "a24e16d8f8f9383a95b77050f4d9fd2f5733eec1d63ef3c23ebf9918173669a7",
                dkSHA3: "1149f17c3c4ac6ab1e3e2d9d8bd0171355ac0fa31bb8855c48ceade874c0864b",
                ctSHA3: "59b53ea25088a7ab010aea8d187fb2542fff153cadfaaf9a4b11f47a1b2588e5",
                sharedSecretHex: "42f558b0bc5d700a911b0fc67f62376f7aee4667f1969e03f18bdfdf3c59fbdc",
                rejectedSecretHex: "9e51562e9a581c5c19710dd3157c0582ede68ffbf0769ec53ad7e439d1a9beec"
            ),
            KATVector(
                variant: .mlkem1024,
                seed: zSeed,
                coins: zCoins,
                ekSHA3: "9f62e8c88195d7ad50b14514fbe94a887554204da7a40dafbe72c5e15d39e969",
                dkSHA3: "ed78c8ae08ce4952cb6626fc14dfb008362ff13a92c9ea5afb09f47841908bb4",
                ctSHA3: "ecccadf704142d9c85715cb7a2390216a2e0a01728c28c825f2396be88766a03",
                sharedSecretHex: "760a9793cd6c81c3cdeb8c679ae7f5741caaa97452898345fc081fef29069885",
                rejectedSecretHex: "83ef28a83983270ec78f3919f42edb9994edeb37602bc77667096b52ce610a54"
            ),
            KATVector(
                variant: .mlkem1024,
                seed: sSeed,
                coins: sCoins,
                ekSHA3: "61349e5c131a7e116a0463861d7d18663c5627c38c7147ddaadfd48acd7a4535",
                dkSHA3: "f0db5d938027fcd9bad87847d52c14cf0c4abcf0703b749793f212111ffb303b",
                ctSHA3: "50cf749566751752bf5f08f2b581c4e40c6a6574e169062b87885ed88dd5ac96",
                sharedSecretHex: "738a88cd9a25861e9a37c65a67ec1b39f069aed9646ede89410ace47a96a9b57",
                rejectedSecretHex: "4330194f742a4ba75a496a26fa176970e79907a36df3f69884c63a1664036299"
            )
        ]
    }

    @Test(
        "Matches independent FIPS 203 reference oracle across ML-KEM-512, 768, 1024 on every backend",
        arguments: backends
    )
    func independentFIPS203KnownAnswerVectors(backend: MLKEMBackend) throws {
        for vec in Self.independentVectors {
            let dk = try MLKEM.DecapsulationKey(
                variant: vec.variant,
                seed: vec.seed,
                backend: backend
            )
            #expect(hexLower(SHA3.sha3_256(dk.encapsulationKey.rawRepresentation)) == vec.ekSHA3)
            #expect(hexLower(SHA3.sha3_256(dk.rawRepresentation)) == vec.dkSHA3)

            let enc = try dk.encapsulationKey.encapsulate(randomness: vec.coins, backend: backend)
            #expect(hexLower(SHA3.sha3_256(enc.ciphertext)) == vec.ctSHA3)
            #expect(hexLower(enc.sharedSecret) == vec.sharedSecretHex)

            let dec = try dk.decapsulate(enc.ciphertext, backend: backend)
            #expect(hexLower(dec) == vec.sharedSecretHex)

            var badCT = enc.ciphertext
            badCT[0] ^= 0x01
            let rej = try dk.decapsulate(badCT, backend: backend)
            #expect(hexLower(rej) == vec.rejectedSecretHex)
        }
    }

    @Test("Rejects non-canonical 12-bit coefficients (3329 and 4095) at start, middle, and end of ek")
    func rejectsNonCanonicalCoefficientsEverywhere() throws {
        for variant in MLKEM.Variant.allCases {
            let dk = try MLKEM.DecapsulationKey(variant: variant)
            let polyBytes = Int(variant.rawValue) * 384
            let offsets = [0, (polyBytes / 6) * 3, polyBytes - 3]
            for off in offsets {
                for badVal: UInt16 in [3329, 4095] {
                    // Corrupt even coefficient (low 12 bits of 3-byte pair)
                    var ekEven = dk.encapsulationKey.rawRepresentation
                    ekEven[off] = UInt8(badVal & 0xff)
                    ekEven[off + 1] = (ekEven[off + 1] & 0xf0) | UInt8(badVal >> 8)
                    #expect(throws: MLKEMError.invalidEncapsulationKey) {
                        _ = try MLKEM.EncapsulationKey(variant: variant, rawRepresentation: ekEven)
                    }
                    // Corrupt odd coefficient (high 12 bits of 3-byte pair)
                    var ekOdd = dk.encapsulationKey.rawRepresentation
                    ekOdd[off + 1] = (ekOdd[off + 1] & 0x0f) | UInt8((badVal & 0x0f) << 4)
                    ekOdd[off + 2] = UInt8(badVal >> 4)
                    #expect(throws: MLKEMError.invalidEncapsulationKey) {
                        _ = try MLKEM.EncapsulationKey(variant: variant, rawRepresentation: ekOdd)
                    }
                }
            }
        }
    }

    @Test(
        "Rejects corrupted s_hat in dk, truncated/oversized inputs, and verifies 100 ciphertext mutations match SHAKE256(z || ct)"
    )
    func rejectsMalformedInputsAndFuzzesImplicitRejection() throws {
        // Length checks
        #expect(throws: MLKEMError.invalidSeedLength(expected: 64, actual: 32)) {
            _ = try MLKEM.DecapsulationKey(variant: .mlkem768, seed: [UInt8](repeating: 0, count: 32))
        }
        let dk = try MLKEM.DecapsulationKey(variant: .mlkem768)
        #expect(throws: MLKEMError.invalidRandomnessLength(expected: 32, actual: 16)) {
            _ = try dk.encapsulationKey.encapsulate(randomness: [UInt8](repeating: 0, count: 16))
        }
        #expect(throws: MLKEMError.invalidEncapsulationKeyLength(expected: 1184, actual: 1183)) {
            _ = try MLKEM.EncapsulationKey(variant: .mlkem768, rawRepresentation: [UInt8](repeating: 0, count: 1183))
        }
        #expect(throws: MLKEMError.invalidDecapsulationKeyLength(expected: 2400, actual: 2399)) {
            _ = try MLKEM.DecapsulationKey(variant: .mlkem768, rawRepresentation: [UInt8](repeating: 0, count: 2399))
        }
        #expect(throws: MLKEMError.invalidCiphertextLength(expected: 1088, actual: 1087)) {
            _ = try dk.decapsulate([UInt8](repeating: 0, count: 1087))
        }

        // Corrupted s_hat (>= 3329) inside dk must be rejected by decapsulate
        var badDK = dk.rawRepresentation
        badDK[0] = 0x01
        badDK[1] = (badDK[1] & 0xf0) | 0x0d
        let enc = try dk.encapsulationKey.encapsulate()
        let loadedBad = try MLKEM.DecapsulationKey(variant: .mlkem768, rawRepresentation: badDK)
        #expect(throws: MLKEMError.invalidDecapsulationKey) {
            _ = try loadedBad.decapsulate(enc.ciphertext)
        }

        // 100 single-bit ciphertext mutations must ALL yield exact FIPS 203 J(z || ct) = SHAKE256(z || ct, 32)
        let z = Array(dk.rawRepresentation.suffix(32))
        for i in 0 ..< 100 {
            var mut = enc.ciphertext
            mut[(i * 11) % mut.count] ^= UInt8(1) << (i % 8)
            let got = try dk.decapsulate(mut)
            let expected = SHA3.shake256(z + mut, outputLength: 32)
            #expect(got == expected)
            #expect(got != enc.sharedSecret)
        }
    }
}
