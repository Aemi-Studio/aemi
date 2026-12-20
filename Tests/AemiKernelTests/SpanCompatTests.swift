import AemiKernel
import Testing

/// Verifies `SpanCompat` back-deployed borrowing helpers across `Array`, `ArraySlice`, `ContiguousArray`,
/// `String`, and `Substring` on macOS 15+ / iOS 18+ / Linux.
struct SpanCompatTests {
    @Test func `Array withSpan, withMutableSpan, and withRawSpan preserve contents and mutations`() {
        var bytes: [UInt8] = [1, 2, 3, 4]
        let sum = bytes.withSpan { span -> Int in
            var total = 0
            for i in 0 ..< span.count { total += Int(span[i]) }
            return total
        }
        #expect(sum == 10)
        bytes.withMutableSpan { span in
            span[0] = 9
            span[3] = 8
        }
        #expect(bytes == [9, 2, 3, 8])
        let byteCount = bytes.withRawSpan { $0.byteCount }
        #expect(byteCount == 4)
        let sliceCount = bytes[1 ..< 3].withSpan { $0.count }
        #expect(sliceCount == 2)
    }

    @Test func `ContiguousArray, String, and Substring borrow spans with zero copy on UTF-8`() {
        var contig: ContiguousArray<UInt8> = [10, 20, 30]
        contig.withMutableSpan { $0[1] = 25 }
        #expect(contig.withSpan { $0[1] } == 25)

        let text = "hello café"
        let utf8Count = text.withUTF8Span { $0.count }
        #expect(utf8Count == text.utf8.count)
        let sub = text.dropFirst(6)
        let subCount = sub.withUTF8Span { $0.count }
        #expect(subCount == sub.utf8.count)
    }
}
