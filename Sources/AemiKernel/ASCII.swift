/// ASCII classification primitives. The byte-level statics are the hot-path primitive used by the
/// scanners and codecs; the `Character` conveniences mirror them for grapheme-oriented callers
/// (e.g. URLBuilder's component validation). Consolidates the inline byte ranges scattered through
/// AemiJSON with URLBuilder's `Character` helpers.
public enum ASCII {
    /// @fc:proof realizes smt2:isDigit
    /// @fc:spec ensures: implies(result, b >= 48 && b <= 57)
    /// @fc:spec ensures: implies(b < 48 || b > 57, !result)
    @inlinable public static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    /// @fc:proof realizes smt2:isUppercase
    /// @fc:spec ensures: implies(result, b >= 65 && b <= 90)
    /// @fc:spec ensures: implies(b < 65 || b > 90, !result)
    @inlinable public static func isUppercase(_ b: UInt8) -> Bool { b >= 0x41 && b <= 0x5A }

    /// @fc:proof realizes smt2:isLowercase
    /// @fc:spec ensures: implies(result, b >= 97 && b <= 122)
    /// @fc:spec ensures: implies(b < 97 || b > 122, !result)
    @inlinable public static func isLowercase(_ b: UInt8) -> Bool { b >= 0x61 && b <= 0x7A }

    /// @fc:proof realizes smt2:isAlpha
    /// @fc:spec ensures: implies(result, (b >= 65 && b <= 90) || (b >= 97 && b <= 122))
    @inlinable public static func isAlpha(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }

    /// @fc:proof realizes smt2:isAlphanumeric
    /// @fc:spec ensures: implies(result, (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122))
    @inlinable public static func isAlphanumeric(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
    }

    /// @fc:proof realizes smt2:isHexDigit
    /// @fc:spec ensures: implies(result, (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102))
    @inlinable
    public static func isHexDigit(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    /// RFC 3986 §2.2 sub-delimiters: `! $ & ' ( ) * + , ; =`.
    @inlinable
    public static func isSubDelimiter(_ b: UInt8) -> Bool {
        switch b {
            case UInt8(ascii: "!"), UInt8(ascii: "$"), UInt8(ascii: "&"), UInt8(ascii: "'"),
                UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"),
                UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "="):
                return true
            default:
                return false
        }
    }
}

// Not in Embedded Swift: comparing `Character`s needs the standard library's Unicode tables. The `UInt8`
// statics above are all Embedded code may use.
#if !hasFeature(Embedded)
    extension Character {
        @inlinable public var isASCIIAlpha: Bool {
            ("a" ... "z").contains(self) || ("A" ... "Z").contains(self)
        }
        @inlinable public var isASCIIDigit: Bool { ("0" ... "9").contains(self) }
        @inlinable public var isASCIIAlphanumeric: Bool { isASCIIAlpha || isASCIIDigit }
        @inlinable public var isASCIIHexDigit: Bool {
            isASCIIDigit || ("a" ... "f").contains(self) || ("A" ... "F").contains(self)
        }
        @inlinable public var isSubDelimiter: Bool {
            switch self {
                case "!", "$", "&", "'", "(", ")", "*", "+", ",", ";", "=": true
                default: false
            }
        }
    }
#endif
