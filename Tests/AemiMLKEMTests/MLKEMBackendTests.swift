import CAemiMLKEM
import Testing

@testable import AemiMLKEM

private func makeBytes(count: Int, mul: Int, add: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: count)
    for i in 0 ..< count {
        out[i] = UInt8(truncatingIfNeeded: i &* mul &+ add)
    }
    return out
}

@Suite("ML-KEM Backend Parity")
struct MLKEMBackendTests {
    static let backends = MLKEMBackend.allCases.filter { $0 != .fastest && $0.isAvailable }

    @Test("NTT, InvNTT, and basemul are bit-for-bit identical across all available backends", arguments: backends)
    func polynomialPrimitivesMatchScalar(backend: MLKEMBackend) {
        var rng: UInt64 = 0x1234_5678_9abc_def0
        func nextCoeff() -> Int16 {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int16(Int32((rng >> 33) % 3329))
        }

        let polyA = (0 ..< 256).map { _ in nextCoeff() }
        let polyB = (0 ..< 256).map { _ in nextCoeff() }

        var nttRef = polyA
        var nttGot = polyA
        aemi_mlkem_ntt(&nttRef, MLKEMBackend.scalar.rawValue)
        aemi_mlkem_ntt(&nttGot, backend.rawValue)
        #expect(nttGot == nttRef)

        var nttB = polyB
        aemi_mlkem_ntt(&nttB, backend.rawValue)

        var prodRef = [Int16](repeating: 0, count: 256)
        var prodGot = [Int16](repeating: 0, count: 256)
        aemi_mlkem_basemul_acc(&prodRef, nttRef, nttB, 0, MLKEMBackend.scalar.rawValue)
        aemi_mlkem_basemul_acc(&prodGot, nttGot, nttB, 0, backend.rawValue)
        #expect(prodGot == prodRef)

        // Accumulate mode
        aemi_mlkem_basemul_acc(&prodRef, nttRef, nttB, 1, MLKEMBackend.scalar.rawValue)
        aemi_mlkem_basemul_acc(&prodGot, nttGot, nttB, 1, backend.rawValue)
        #expect(prodGot == prodRef)

        var invRef = prodRef
        var invGot = prodGot
        aemi_mlkem_invntt(&invRef, MLKEMBackend.scalar.rawValue)
        aemi_mlkem_invntt(&invGot, backend.rawValue)
        #expect(invGot == invRef)
    }

    @Test(
        "KeyGen, Encaps, Decaps, and implicit rejection are bit-for-bit identical across backends",
        arguments: backends,
        MLKEM.Variant.allCases
    )
    func fullKemMatchesScalar(backend: MLKEMBackend, variant: MLKEM.Variant) throws {
        let seed = makeBytes(count: 64, mul: 17, add: Int(variant.rawValue))
        let coins = makeBytes(count: 32, mul: 31, add: 7)

        let refDK = try MLKEM.DecapsulationKey(variant: variant, seed: seed, backend: .scalar)
        let gotDK = try MLKEM.DecapsulationKey(variant: variant, seed: seed, backend: backend)
        #expect(gotDK.encapsulationKey.rawRepresentation == refDK.encapsulationKey.rawRepresentation)
        #expect(gotDK.rawRepresentation == refDK.rawRepresentation)

        let refEnc = try refDK.encapsulationKey.encapsulate(randomness: coins, backend: .scalar)
        let gotEnc = try gotDK.encapsulationKey.encapsulate(randomness: coins, backend: backend)
        #expect(gotEnc.ciphertext == refEnc.ciphertext)
        #expect(gotEnc.sharedSecret == refEnc.sharedSecret)

        let refSS = try refDK.decapsulate(refEnc.ciphertext, backend: .scalar)
        let gotSS = try gotDK.decapsulate(gotEnc.ciphertext, backend: backend)
        #expect(gotSS == refEnc.sharedSecret)
        #expect(gotSS == refSS)

        var tampered = gotEnc.ciphertext
        tampered[tampered.count / 2] ^= 0x01
        let refReject = try refDK.decapsulate(tampered, backend: .scalar)
        let gotReject = try gotDK.decapsulate(tampered, backend: backend)
        #expect(gotReject == refReject)
        #expect(gotReject != refSS)
    }
}
