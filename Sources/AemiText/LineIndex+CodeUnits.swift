internal import AemiKernels

extension LineIndex {
    /// The code units a column is counted in: what LSP calls a position encoding (`utf-8`, `utf-16`, `utf-32`), and SARIF
    /// a column kind. UTF-16 is LSP's default; UTF-32 counts Unicode scalars.
    public enum CodeUnits: String, Sendable, Hashable, CaseIterable {
        case utf8 = "utf-8"
        case utf16 = "utf-16"
        case utf32 = "utf-32"
    }

    /// A 0-based line and a 0-based column counted in some ``CodeUnits``, as LSP counts them.
    public struct Position: Sendable, Hashable, CustomStringConvertible {
        public var line: Int
        public var character: Int

        public init(line: Int, character: Int) {
            self.line = line
            self.character = character
        }

        public var description: String { "\(line):\(character)" }
    }

    /// The byte offset line `line`'s content ends at, before its break (0-based `line`).
    public func end(ofLine line: Int) -> Int {
        guard line + 1 < lineCount else { return byteCount }
        // The next line starts after the break: LF, a lone CR, or CRLF, two bytes.
        let next = start(ofLine: line + 1)
        let crlf = next - 2 >= start(ofLine: line) && byte(at: next - 2) == 0x0D && byte(at: next - 1) == 0x0A
        return next - (crlf ? 2 : 1)
    }

    /// The bytes of line `line`, without its break (0-based `line`).
    public func content(ofLine line: Int) -> ArraySlice<UInt8> { slice(start(ofLine: line) ..< end(ofLine: line)) }

    /// The 0-based line holding byte `offset`, clamped into the buffer (`0 ... count`); the offset of a break is on its line.
    public func line(containing offset: Int) -> Int {
        lineIndex(containing: Swift.min(Swift.max(0, offset), byteCount))
    }

    /// The position of byte `offset`, its column counted in `units`; the offset is clamped into the buffer, and one inside a
    /// line's break or inside a character is counted as at the break or after the character's bytes before it.
    /// - Complexity: O(log *l*) in the lines, plus O(*c*) in the column when the line holds a byte outside ASCII.
    public func position(of offset: Int, in units: CodeUnits) -> Position {
        let line = line(containing: offset)
        let start = start(ofLine: line)
        let column = Swift.min(Swift.max(0, offset), end(ofLine: line)) - start
        return Position(line: line, character: Self.count(slice(start ..< start + Swift.max(0, column)), in: units))
    }

    /// The byte offset of `position`, its column counted in `units`. A column past the line's end is clamped to the end, as
    /// LSP asks; one inside a character, such as between the two halves of a UTF-16 surrogate pair, gives the character's
    /// start. Nil when there is no such line.
    /// - Complexity: O(1) when the line is ASCII up to the column, else O(*c*) in the column.
    public func offset(of position: Position, in units: CodeUnits) -> Int? {
        guard position.line >= 0, position.line < lineCount else { return nil }
        let start = start(ofLine: position.line)
        let line = content(ofLine: position.line)
        let target = Swift.max(0, position.character)
        if units == .utf8 { return start + Swift.min(target, line.count) }
        var consumed = 0
        var counted = 0
        var iterator = line.makeIterator()
        var parser = Unicode.UTF8.ForwardParser()
        scan: while counted < target {
            let length: Int
            let width: Int
            switch parser.parseScalar(from: &iterator) {
                case .valid(let encoded):
                    length = encoded.count
                    width = units == .utf16 && Unicode.UTF8.decode(encoded).value > 0xFFFF ? 2 : 1
                case .error(let errorLength):
                    // One replacement character per maximal invalid subsequence, as `String(decoding:as:)` counts.
                    length = errorLength
                    width = 1
                case .emptyInput:
                    break scan
            }
            guard counted + width <= target else { break scan }
            counted += width
            consumed += length
        }
        return start + consumed
    }

    /// The code units `bytes` (UTF-8, maybe invalid) take in `units`.
    static func count(_ bytes: ArraySlice<UInt8>, in units: CodeUnits) -> Int {
        guard units != .utf8 else { return bytes.count }
        let first = bytes.withUnsafeBufferPointer { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return unsafe AemiKernels.firstNonASCII(base: base, count: buffer.count)
        }
        guard first < bytes.count else { return bytes.count }
        var counted = first
        var iterator = bytes[(bytes.startIndex + first)...].makeIterator()
        var parser = Unicode.UTF8.ForwardParser()
        while true {
            switch parser.parseScalar(from: &iterator) {
                case .valid(let encoded):
                    counted += units == .utf16 && Unicode.UTF8.decode(encoded).value > 0xFFFF ? 2 : 1
                case .error:
                    counted += 1
                case .emptyInput:
                    return counted
            }
        }
    }
}
