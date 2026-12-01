// swiftlint:disable:next extension_access_modifier
extension Varint {
    /// Appends `value` as an unsigned LEB128 varint straight into a ``ByteSink`` (one capacity check,
    /// zero CoW checks).
    @inlinable
    @inline(__always)
    public static func append(_ value: UInt64, to sink: inout ByteSink) {
        if value < 0x80 {
            sink.append(UInt8(truncatingIfNeeded: value))
            return
        }
        unsafe sink.appendWriting(maxCount: maxEncodedLength) { out in
            var v = value
            var w = 0
            while v >= 0x80 {
                unsafe out[w] = UInt8(truncatingIfNeeded: v & 0x7F) | 0x80
                v >>= 7
                w &+= 1
            }
            unsafe out[w] = UInt8(truncatingIfNeeded: v)
            return w &+ 1
        }
    }
}
