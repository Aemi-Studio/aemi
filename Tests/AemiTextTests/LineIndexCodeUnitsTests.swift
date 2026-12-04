import AemiTestKit
import AemiText
import Testing

/// Positions in UTF-8, UTF-16 and UTF-32 against the standard library's own views of each line, over lines dense in
/// ASCII, two-, three- and four-byte characters, every kind of break, and invalid bytes.
struct LineIndexCodeUnitsTests {
    private static let pieces: [[UInt8]] = [
        Array("a".utf8), Array("é".utf8), Array("€".utf8), Array("😀".utf8), [0x0A], [0x0D], [0x0D, 0x0A], [0xFF],
        [0xE2, 0x82]
    ]

    /// The code units of `bytes` as `String(decoding:as:)` reads them.
    private static func units(_ bytes: ArraySlice<UInt8>, _ units: LineIndex.CodeUnits) -> Int {
        let text = String(decoding: bytes, as: UTF8.self)
        switch units {
            case .utf8: return bytes.count
            case .utf16: return text.utf16.count
            case .utf32: return text.unicodeScalars.count
        }
    }

    @Test func `every character boundary goes to a position and back`() {
        var generator = SeededRNG(seed: 0x15B)
        for _ in 0 ..< 300 {
            var bytes: [UInt8] = []
            var boundaries: Set<Int> = [0]
            for _ in 0 ..< generator.int(40) {
                bytes += Self.pieces[generator.int(Self.pieces.count)]
                boundaries.insert(bytes.count)
            }
            let index = LineIndex(bytes, breaks: .lineFeedOrReturn)
            for offset in boundaries.sorted() {
                let line = index.line(containing: offset)
                let start = index.start(ofLine: line)
                let end = index.end(ofLine: line)
                #expect(start <= end && end <= index.byteCount)
                guard offset <= end else { continue }  // inside a break
                for units in LineIndex.CodeUnits.allCases {
                    let position = index.position(of: offset, in: units)
                    #expect(position.line == line)
                    #expect(position.character == Self.units(bytes[start ..< offset], units))
                    // Invalid bytes round-trip only to where their replacement character starts.
                    let back = index.offset(of: position, in: units)
                    let valid = String(validating: bytes[start ..< end], as: UTF8.self) != nil
                    if valid || units == .utf8 { #expect(back == offset, "\(bytes) \(offset) \(units)") }
                }
            }
        }
    }

    @Test func `a column past the end clamps, one inside a surrogate pair gives the character's start`() throws {
        let index = LineIndex(Array("a😀b\r\nzz".utf8), breaks: .lineFeedOrReturn)
        #expect(index.end(ofLine: 0) == 6)
        #expect(Array(index.content(ofLine: 0)) == Array("a😀b".utf8))
        #expect(index.offset(of: .init(line: 0, character: 2), in: .utf16) == 1)
        #expect(index.offset(of: .init(line: 0, character: 3), in: .utf16) == 5)
        #expect(index.offset(of: .init(line: 0, character: 99), in: .utf16) == 6)
        #expect(index.offset(of: .init(line: 0, character: 2), in: .utf32) == 5)
        #expect(index.offset(of: .init(line: 1, character: 1), in: .utf8) == 9)
        #expect(index.offset(of: .init(line: 2, character: 0), in: .utf8) == nil)
        #expect(index.position(of: 7, in: .utf16) == .init(line: 0, character: 4), "inside the break: at its start")
        #expect(index.position(of: 99, in: .utf16) == .init(line: 1, character: 2))
        #expect(LineIndex.CodeUnits(rawValue: "utf-16") == .utf16)
    }
}
