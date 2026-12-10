import AemiKernels
import Testing

@Suite("AemiKernels SecretBuffer & SecretBox")
struct SecretBufferTests {
    @Test func `SecretBuffer init(taking:) scrubs caller array and compares in constant time`() {
        var raw: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44]
        let a = SecretBuffer(taking: &raw)
        #expect(raw.isEmpty)
        #expect(a.count == 8)

        let b = SecretBuffer(copying: [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44])
        let c = SecretBuffer(copying: [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x45])
        #expect(a.constantTimeEquals(b))
        #expect(!a.constantTimeEquals(c))

        let firstByte = a.withSpan { span in span[0] }
        #expect(firstByte == 0xDE)
        #expect(a.description == "<SecretBuffer redacted (8 bytes)>")
        #expect(!a.debugDescription.contains("222"))
    }

    @Test func `SecretBuffer zeroize clears bytes in place without CoW`() {
        var buf = SecretBuffer(copying: [1, 2, 3, 4, 5, 6, 7, 8])
        buf.zeroize()
        let allZero = buf.withSpan { span in
            var sum: UInt8 = 0
            for i in 0 ..< span.count { sum |= span[i] }
            return sum == 0
        }
        #expect(allZero)
    }

    @Test func `SecretBox shares immutable locked storage and redacts descriptions`() {
        var raw: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
        let box1 = SecretBox(taking: &raw)
        let box2 = SecretBox(copying: [0xAA, 0xBB, 0xCC, 0xDD])
        let box3 = SecretBox(copying: [0xAA, 0xBB, 0xCC, 0xDE])

        #expect(raw.isEmpty)
        #expect(box1.constantTimeEquals(box2))
        #expect(!box1.constantTimeEquals(box3))
        #expect(String(describing: box1) == "<SecretBox redacted (4 bytes)>")
        let count = box1.withSpan { $0.count }
        #expect(count == 4)
    }
}
