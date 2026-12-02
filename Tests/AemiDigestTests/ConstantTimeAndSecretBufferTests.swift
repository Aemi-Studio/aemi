import AemiDigest
import AemiKernels
import Testing

@Suite("Constant-time crypto & SecretBuffer")
struct ConstantTimeAndSecretBufferTests {
    @Test func `constantTimeEqual matches byte equality across lengths and positions`() {
        #expect(AemiKernels.constantTimeEqual([], []))
        #expect(AemiKernels.constantTimeEqual([1, 2, 3], [1, 2, 3]))
        #expect(!AemiKernels.constantTimeEqual([1, 2, 3], [1, 2]))
        #expect(!AemiKernels.constantTimeEqual([1, 2, 3], [0, 2, 3]))
        #expect(!AemiKernels.constantTimeEqual([1, 2, 3], [1, 2, 4]))

        let a = (0 ..< 64).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        for flip in 0 ..< 64 {
            var b = a
            b[flip] ^= 0x01
            #expect(!AemiKernels.constantTimeEqual(a, b))
            #expect(!ContentDigest.constantTimeEqual(a, b))
        }
        #expect(ContentDigest.constantTimeEqual(a, a))
    }

    @Test func `secureZero wipes every byte in place`() {
        var key: [UInt8] = Array(repeating: 0xA5, count: 64)
        AemiKernels.secureZero(&key)
        #expect(key.allSatisfy { $0 == 0 })
    }

    @Test func `SecretBuffer copies, compares in constant time, and zeroizes`() {
        let raw: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44]
        var bufA = SecretBuffer(copying: raw)
        let bufB = SecretBuffer(copying: raw)
        let bufC = SecretBuffer(copying: [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x45])

        let same = bufA.constantTimeEquals(bufB)
        let diff = bufA.constantTimeEquals(bufC)
        #expect(same)
        #expect(!diff)

        bufA.zeroize()
        let allZero = bufA.withUnsafeBytes { ptr in ptr.allSatisfy { $0 == 0 } }
        #expect(allZero)
    }
}
