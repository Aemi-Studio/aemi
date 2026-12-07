import Testing

@testable import AemiKernel

/// Given a capacity of 0, the standard library's `[UInt8](unsafeUninitializedCapacity:initializingWith:)` hands its body the
/// storage every empty array shares and stores the count into it: Sunset's thread-sanitizer run reported that write, from an
/// empty base64 payload, against a test reading an empty array's count.
struct ByteArraysTests {
    /// Where every empty array's elements are.
    private static var sharedEmpty: UnsafePointer<UInt8>? { [UInt8]().withUnsafeBufferPointer { $0.baseAddress } }

    @Test func zeroCapacityNeverHandsOutTheStorageEmptyArraysShare() {
        var seen: UnsafeMutablePointer<UInt8>?
        let made = ByteArrays.uninitialized(capacity: 0) { buffer, initialized in
            seen = buffer.baseAddress
            initialized = 0
        }
        #expect(made.isEmpty)
        #expect(seen != nil, "a buffer of its own, as the standard library's always has an address")
        #expect(seen.map { UnsafePointer($0) } != Self.sharedEmpty)
    }

    @Test func zeroCapacityThrowsWhatTheBodyThrows() {
        struct Refused: Error, Equatable {}
        #expect(throws: Refused()) {
            try ByteArrays.uninitialized(capacity: 0) { (_, _) throws(Refused) in throw Refused() }
        }
    }

    @Test func anyOtherCapacityIsTheStandardLibrarys() {
        let made = ByteArrays.uninitialized(capacity: 4) { buffer, initialized in
            for index in 0 ..< 3 { buffer[index] = UInt8(index + 1) }
            initialized = 3
        }
        #expect(made == [1, 2, 3])
    }

    @Test func everyCodecMakesAnEmptyResultFromEmptyInput() throws {
        let none: [UInt8] = []
        #expect(Hex.encode(none).isEmpty)
        #expect(try Hex.decode(none).isEmpty)
        #expect(Base64.encode(none, options: .strict).isEmpty)
        #expect(SpanAccess.read(none) { Base64.encode($0, options: .strict) }.isEmpty)
        #expect(try Base64.decode(none, options: .strict).isEmpty)
        let decodedSpan = try SpanAccess.read(none) { (span) throws(Base64.DecodeError) in
            try Base64.decode(span, options: .strict)
        }
        #expect(decodedSpan.isEmpty)
        #expect(PercentCoding.encode(none).isEmpty)
        #expect(PercentCoding.decode(none) == [])
    }
}
