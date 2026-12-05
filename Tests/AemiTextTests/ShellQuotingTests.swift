import AemiText
import Testing

@Suite
struct ShellQuotingTests {
    @Test func `plain paths stay unquoted and special characters are single-quoted`() {
        #expect(ShellQuoting.quote("/tmp/a_b-c.txt") == "/tmp/a_b-c.txt")
        #expect(ShellQuoting.quote("/tmp/my file.txt") == "'/tmp/my file.txt'")
        #expect(ShellQuoting.quote("/tmp/it's.txt") == #"'/tmp/it'\''s.txt'"#)
    }

    @Test func `rejects control characters and line separators`() {
        #expect(ShellQuoting.quote("/tmp/bad\nname") == nil)
        #expect(ShellQuoting.quote("/tmp/bad\u{0003}name") == nil)
        #expect(ShellQuoting.quote("/tmp/bad\u{007F}name") == nil)
        #expect(ShellQuoting.quote("/tmp/bad\u{0085}name") == nil)
        #expect(ShellQuoting.quote("/tmp/bad\u{2028}name") == nil)
        #expect(ShellQuoting.quote("/tmp/bad\u{2029}name") == nil)
    }

    @Test func `join rejects empty arrays and any unsafe element`() {
        #expect(ShellQuoting.join([]) == nil)
        #expect(ShellQuoting.join(["/a", "/b c"]) == "/a '/b c'")
        #expect(ShellQuoting.join(["/a", "/b\rc"]) == nil)
    }
}
