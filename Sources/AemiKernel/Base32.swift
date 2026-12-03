/// RFC 4648 §6 Base32 codec (standard uppercase `A–Z`, `2–7` alphabet with `=` padding).
///
/// Freestanding & Foundation-free (Embedded Swift compatible): decoding accepts lowercase letters,
/// ASCII spaces, dashes, and optional trailing `=` padding (as TOTP/HOTP secrets and recovery codes
/// are commonly entered); encoding emits canonical padded RFC 4648 output.
public enum Base32 {
    /// Thrown when a Base32 string contains an invalid character or truncated bit-group.
    public struct InvalidEncoding: Error, Equatable, Sendable {
        public init() {}
    }

    private static let alphabet: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    /// Encodes `bytes` into canonical padded RFC 4648 Base32 ASCII.
    public static func encode(_ bytes: [UInt8]) -> String {
        guard !bytes.isEmpty else { return "" }
        var out: [UInt8] = []
        out.reserveCapacity(((bytes.count + 4) / 5) * 8)

        var buffer: UInt32 = 0
        var bitsLeft = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bitsLeft += 8
            while bitsLeft >= 5 {
                bitsLeft -= 5
                out.append(alphabet[Int((buffer >> bitsLeft) & 0x1F)])
            }
        }
        if bitsLeft > 0 {
            out.append(alphabet[Int((buffer << (5 - bitsLeft)) & 0x1F)])
        }
        while out.count % 8 != 0 {
            out.append(0x3D)  // '='
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Decodes an RFC 4648 Base32 string (ignoring spaces, dashes, and padding; case-insensitive).
    public static func decode(_ encoded: String) throws(InvalidEncoding) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity((encoded.utf8.count * 5) / 8)

        var buffer: UInt32 = 0
        var bitsLeft = 0
        for raw in encoded.utf8 {
            if raw == 0x20 || raw == 0x2D || raw == 0x3D { continue }  // ' ', '-', '='
            let val: UInt32
            switch raw {
                case 0x41 ... 0x5A: val = UInt32(raw - 0x41)  // 'A'...'Z' -> 0...25
                case 0x61 ... 0x7A: val = UInt32(raw - 0x61)  // 'a'...'z' -> 0...25
                case 0x32 ... 0x37: val = UInt32(raw - 0x32) + 26  // '2'...'7' -> 26...31
                default: throw InvalidEncoding()
            }
            buffer = (buffer << 5) | val
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                out.append(UInt8((buffer >> bitsLeft) & 0xFF))
            }
        }
        // A valid RFC 4648 Base32 stream has 0, 1, 2, 3, or 4 trailing zero-padding bits
        // (corresponding to 8, 5, 2, 7, or 4 symbols mod 8); >= 5 leftover bits means an extra stray symbol.
        if bitsLeft >= 5 {
            throw InvalidEncoding()
        }
        if bitsLeft > 0, (buffer & ((1 << bitsLeft) - 1)) != 0 {
            throw InvalidEncoding()
        }
        return out
    }
}
