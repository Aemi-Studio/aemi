import AemiText
import Testing

struct TrimmingTests {
    @Test func `trims what Foundation trims, without copying a substring`() {
        #expect(" \t a b \t ".trimmedHorizontalWhitespace == "a b")
        #expect("\n a \n".trimmedHorizontalWhitespace == "\n a \n")
        #expect("\r\n\u{2003} a b\u{00A0}\n".trimmedWhitespaceAndNewlines == "a b")
        #expect("   ".trimmedWhitespaceAndNewlines.isEmpty)
        #expect("".trimmedHorizontalWhitespace.isEmpty)
        let line: Substring = "xx-a-xx"[...]
        let inner = line.trimming { $0 == "x" }
        #expect(inner == "-a-" && inner.startIndex == line.index(line.startIndex, offsetBy: 2))
    }
}
