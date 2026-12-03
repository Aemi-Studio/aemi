import AemiKernel
import Testing

@Suite("RFC 4648 Base32 codec")
struct Base32Tests {
    @Test func `matches all RFC 4648 Section 10 test vectors`() throws {
        let vectors: [(String, String)] = [
            ("", ""),
            ("f", "MY======"),
            ("fo", "MZXQ===="),
            ("foo", "MZXW6==="),
            ("foob", "MZXW6YQ="),
            ("fooba", "MZXW6YTB"),
            ("foobar", "MZXW6YTBOI======")
        ]
        for (plain, expected) in vectors {
            let encoded = Base32.encode(Array(plain.utf8))
            #expect(encoded == expected)
            let decoded = try Base32.decode(expected)
            #expect(decoded == Array(plain.utf8))
        }
    }

    @Test func `accepts lowercase, dashes, spaces, and unpadded secrets; rejects invalid chars`() throws {
        let decoded = try Base32.decode("mzxw-6ytb oi")
        #expect(String(decoding: decoded, as: UTF8.self) == "foobar")
        #expect(throws: Base32.InvalidEncoding.self) {
            _ = try Base32.decode("INVALID!10")
        }
    }
}
