/// POSIX shell quoting for paths and arguments, rejecting control characters that a terminal line editor would act on.
public enum ShellQuoting {
    /// Returns `true` when `value` contains no C0/C1 control characters, DEL, or Unicode line/paragraph separators.
    public static func isTypeable(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20
                && !(0x7F ... 0x9F).contains(scalar.value)
                && scalar.value != 0x2028
                && scalar.value != 0x2029
        }
    }

    /// Quotes `value` for a POSIX shell, or returns `nil` when `value` contains a control character.
    /// Values containing only ASCII letters, digits, and `/._-+,:@%` are returned verbatim; others are single-quoted.
    public static func quote(_ value: String) -> String? {
        guard isTypeable(value) else { return nil }
        let plain =
            !value.isEmpty
            && value.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII
                    && (scalar.properties.isAlphabetic
                        || ("0" ... "9").contains(scalar)
                        || "/._-+,:@%".unicodeScalars.contains(scalar))
            }
        if plain { return value }
        var escaped = "'"
        for character in value {
            if character == "'" {
                escaped += #"'\''"#
            } else {
                escaped.append(character)
            }
        }
        escaped.append("'")
        return escaped
    }

    /// Joins non-empty `values` with `separator` after quoting each; returns `nil` if empty or any value is unsafe.
    public static func join(_ values: [String], separator: String = " ") -> String? {
        guard !values.isEmpty else { return nil }
        var parts: [String] = []
        parts.reserveCapacity(values.count)
        for value in values {
            guard let quoted = quote(value) else { return nil }
            parts.append(quoted)
        }
        return parts.joined(separator: separator)
    }
}
