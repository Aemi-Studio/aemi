import AemiKernel
import Testing

@Suite
struct ByteSinkAndDecimalFormatTests {
    @Test
    func `ByteSink grows, shifts, overwrites, and finishes identically to Array`() {
        var sink = ByteSink(capacity: 4)
        var expected: [UInt8] = []
        sink.append(0x7B)  // '{'
        expected.append(0x7B)
        sink.append(0x22, 0x61)
        expected += [0x22, 0x61]
        sink.append(0x74, 0x72, 0x75, 0x65)
        expected += [0x74, 0x72, 0x75, 0x65]
        sink.append(0x66, 0x61, 0x6C, 0x73, 0x65)
        expected += [0x66, 0x61, 0x6C, 0x73, 0x65]
        sink.append("hello" as StaticString)
        expected += Array("hello".utf8)
        sink.append(repeating: 0x20, count: 80)
        expected += [UInt8](repeating: 0x20, count: 80)
        #expect(sink.count == expected.count)
        // Shift and overwrite like WireWriter length prefixing
        let mark = 10
        sink.shiftTailRight(from: mark, by: 3)
        let prefix: [UInt8] = [0xAA, 0xBB, 0xCC]
        prefix.withUnsafeBufferPointer { buf in unsafe sink.overwrite(at: mark, with: buf) }
        expected.insert(contentsOf: prefix, at: mark)
        #expect(sink.copyBytes() == expected)
        sink.truncate(to: expected.count - 5)
        expected.removeLast(5)
        #expect(sink.finish() == expected)
    }

    @Test
    func `DecimalFormat integer formatting matches String(n) across boundaries`() {
        let signed: [Int64] = [
            0, 1, -1, 9, -9, 10, -10, 99, -99, 100, -100, 999, -999, 1000, -1000, 9999, -9999,
            10_000, -10_000, 999_999, 1_000_000, 123_456_789_012_345, -123_456_789_012_345,
            Int64.max, Int64.min, Int64.min + 1, Int64.max - 1  // swiftlint:disable:this trailing_comma
        ]
        for v in signed {
            var sink = ByteSink(capacity: 32)
            DecimalFormat.appendInteger(v, to: &sink)
            #expect(String(decoding: sink.finish(), as: UTF8.self) == String(v))
        }
        let unsigned: [UInt64] = [0, 1, 9, 10, 99, 100, 999, 1000, 9999, 10_000, UInt64.max - 1, UInt64.max]
        for v in unsigned {
            var sink = ByteSink(capacity: 32)
            DecimalFormat.appendInteger(v, to: &sink)
            #expect(String(decoding: sink.finish(), as: UTF8.self) == String(v))
        }
        var bigSink = ByteSink(capacity: 48)
        DecimalFormat.appendInteger(Int128.min, to: &bigSink)
        #expect(String(decoding: bigSink.finish(), as: UTF8.self) == String(Int128.min))
    }

    @Test
    func `DecimalFormat exact integer parsing handles boundaries and rejects garbage`() {
        func parseS(_ s: String) -> Int64? {
            let b = Array(s.utf8)
            return b.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return unsafe DecimalFormat.parseExactInt64(base, offset: 0, length: buf.count)
            }
        }
        func parseU(_ s: String) -> UInt64? {
            let b = Array(s.utf8)
            return b.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return unsafe DecimalFormat.parseExactUInt64(base, offset: 0, length: buf.count)
            }
        }
        #expect(parseS("0") == 0)
        #expect(parseS("-0") == 0)
        #expect(parseS("9223372036854775807") == Int64.max)
        #expect(parseS("-9223372036854775808") == Int64.min)
        #expect(parseS("9223372036854775808") == nil)
        #expect(parseS("-9223372036854775809") == nil)
        #expect(parseS("12.3") == nil)
        #expect(parseS("") == nil)
        #expect(parseS("-") == nil)
        #expect(parseU("18446744073709551615") == UInt64.max)
        #expect(parseU("18446744073709551616") == nil)
        #expect(parseU("-1") == nil)
    }

    @Test
    func `DecimalFormat writeShortestDouble round-trips finite doubles`() {
        let values: [Double] = [
            0.0, -0.0, 1.0, -1.0, 0.1, 0.2, 0.3, 1e-4, 1e-5, 1e15, 1e16, 1e-308, 1e308,
            .greatestFiniteMagnitude, .leastNonzeroMagnitude, .leastNormalMagnitude, .pi, -.pi,
            -122.4194155, 37.7749295, 123456789012345.0, 1.0000000000000002  // swiftlint:disable:this trailing_comma
        ]
        for v in values {
            var sink = ByteSink(capacity: 32)
            DecimalFormat.appendShortestDouble(v, to: &sink)
            let s = String(decoding: sink.finish(), as: UTF8.self)
            #expect(Double(s)?.bitPattern == v.bitPattern, "value \(v) formatted as \(s)")
        }
    }

    @Test
    func `ByteScan.firstIndexOfStringStop matches scalar oracle across lengths and alignments`() {
        for len in [0, 1, 7, 8, 15, 16, 31, 32, 33, 63, 64, 65, 130] {
            var bytes = [UInt8](repeating: 0x61, count: len)  // 'a'
            #expect(ByteScan.firstIndexOfStringStop(in: bytes, from: 0) == len)
            for stop in [UInt8(0x22), 0x5C, 0x00, 0x1F, 0x80, 0xFF] {
                for pos in Set([
                    0, 1, min(7, max(0, len - 1)), min(15, max(0, len - 1)), min(31, max(0, len - 1)), max(0, len - 1)
                ]) where pos < len {
                    bytes[pos] = stop
                    #expect(ByteScan.firstIndexOfStringStop(in: bytes, from: 0) == pos)
                    bytes[pos] = 0x61
                }
            }
        }
    }
}
