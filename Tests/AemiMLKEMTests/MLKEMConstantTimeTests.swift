import CAemiMLKEM
import Testing

@Suite("ML-KEM Constant-Time Primitives")
struct MLKEMConstantTimeTests {
    @Test("adf_mlkem_equal matches identical buffers and detects every single-bit flip")
    func equalDetectsEveryBitFlip() {
        var base = [UInt8](repeating: 0, count: 64)
        for i in 0 ..< 64 { base[i] = UInt8(i) }

        #expect(adf_mlkem_equal(base, base, 64) == 1)
        #expect(adf_mlkem_equal([], [], 0) == 1)
        for index in 0 ..< 64 {
            for bit in 0 ..< 8 {
                var other = base
                other[index] ^= UInt8(1) << bit
                #expect(adf_mlkem_equal(base, other, 64) == 0, "byte \(index) bit \(bit)")
            }
        }
    }

    @Test("adf_mlkem_wipe zeroes secret memory")
    func wipeLeavesZeros() {
        var secret = [UInt8](repeating: 0xa5, count: 128)
        secret.withUnsafeMutableBytes { buf in
            adf_mlkem_wipe(buf.baseAddress, buf.count)
        }
        #expect(secret == [UInt8](repeating: 0, count: 128))
    }
}
