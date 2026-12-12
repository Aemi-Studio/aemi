import CAemiMLKEM
import Testing

@testable import AemiMLKEM

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { b in
        let hi = b >> 4
        let lo = b & 0x0f
        let h = hi < 10 ? UnicodeScalar(48 + hi) : UnicodeScalar(87 + hi)
        let l = lo < 10 ? UnicodeScalar(48 + lo) : UnicodeScalar(87 + lo)
        return "\(Character(h))\(Character(l))"
    }
    .joined()
}

@Suite("FIPS 202 SHA-3 & SHAKE")
struct SHA3Tests {
    static let backends = MLKEMBackend.allCases.filter { $0 != .fastest && $0.isAvailable }

    @Test("Official NIST FIPS 202 SHA3-256 and SHA3-512 known-answer vectors")
    func sha3KnownAnswers() {
        #expect(
            hex(SHA3.sha3_256([]))
                == "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a"
        )
        #expect(
            hex(SHA3.sha3_256(Array("abc".utf8)))
                == "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532"
        )
        #expect(
            hex(SHA3.sha3_512([]))
                == "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a6"
                + "15b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26"
        )
        #expect(
            hex(SHA3.sha3_512(Array("abc".utf8)))
                == "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e"
                + "10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0"
        )
        // Multi-block input exceeding both SHA3-256 (136 B) and SHA3-512 (72 B) rates:
        let repeated = Array(repeating: UInt8(0x61), count: 200)
        #expect(hex(SHA3.sha3_256(repeated)) == "cce34485baf2bf2aca99b94833892a4f52896d3d153f7b840cc4f9fe695f1387")
        #expect(
            hex(SHA3.sha3_512(repeated))
                == "eae6c85c6904f11075de9f9d5e1064371d000510fa3d2d79d40cf9be34892fb01859d0a0234e138bcb0ad5c84f6c0dca226a414b0c9a2897cb695f5185fe36ec"
        )
        // NIST CAVP SHA3-256 of 1600-bit zero? Test exact NIST SHAKE128 & SHAKE256 of empty & "abc":
        #expect(
            hex(SHA3.shake128([], outputLength: 32))
                == "7f9c2ba4e88f827d616045507605853ed73b8093f6efbc88eb1a6eacfa66ef26"
        )
        #expect(
            hex(SHA3.shake128(Array("abc".utf8), outputLength: 32))
                == "5881092dd818bf5cf8a3ddb793fbcba74097d5c526a6d35f97b83351940f2cc8"
        )
        #expect(
            hex(SHA3.shake256([], outputLength: 32))
                == "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
        )
        #expect(
            hex(SHA3.shake256(Array("abc".utf8), outputLength: 64))
                == "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739"
                + "d5a15bef186a5386c75744c0527e1faa9f8726e462a12a4feb06bd8801e751e4"
        )
    }

    @Test("Multi-way Keccak-f[1600] matches scalar reference across all available backends", arguments: backends)
    func parallelKeccakMatchesScalar(backend: MLKEMBackend) {
        let states: [[UInt64]] = (0 ..< 4)
            .map { lane in
                (0 ..< 25)
                    .map { idx in
                        UInt64(lane + 1) &* 0x9e37_79b9_7f4a_7c15 &+ UInt64(idx) &* 0xbf58_476d_1ce4_e5b9
                    }
            }
        let ref = states

        // 2-way parity
        var s0 = states[0]
        var s1 = states[1]
        var r0 = ref[0]
        var r1 = ref[1]
        aemi_keccak_f1600_x2(&s0, &s1, backend.rawValue)
        aemi_keccak_f1600_x2(&r0, &r1, MLKEMBackend.scalar.rawValue)
        #expect(s0 == r0)
        #expect(s1 == r1)

        // 4-way parity
        var f0 = states[0]
        var f1 = states[1]
        var f2 = states[2]
        var f3 = states[3]
        var q0 = ref[0]
        var q1 = ref[1]
        var q2 = ref[2]
        var q3 = ref[3]
        aemi_keccak_f1600_x4(&f0, &f1, &f2, &f3, backend.rawValue)
        aemi_keccak_f1600_x4(&q0, &q1, &q2, &q3, MLKEMBackend.scalar.rawValue)
        #expect(f0 == q0)
        #expect(f1 == q1)
        #expect(f2 == q2)
        #expect(f3 == q3)
    }
}
