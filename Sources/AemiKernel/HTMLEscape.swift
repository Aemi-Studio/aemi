/// Single-pass SIMD HTML5 text (`&`, `<`, `>`) and double-quoted attribute (`&`, `<`, `>`, `"`, `'`)
/// escaping backed by `ByteSink` + `CAemiKernels/aemi_escape_html_text` / `aemi_escape_html_attr`.
///
/// Replaces per-repo hand-rolled `replacingOccurrences` / character-loop HTML escapers across the
/// family with a single Foundation-free, zero-false-stop (ignores `\n`/`\t`/`\r`) NEON/AVX2 kernel.
public enum HTMLEscape {
    /// Escapes HTML5 text content (`&`, `<`, `>`), returning UTF-8 bytes.
    public static func escapeTextBytes(_ value: String) -> [UInt8] {
        guard !value.isEmpty else { return [] }
        var sink = ByteSink(capacity: value.utf8.count)
        sink.appendEscapedHTMLText(value)
        return sink.finish()
    }

    /// Escapes HTML5 text content (`&`, `<`, `>`), returning a `String`.
    public static func escapeText(_ value: String) -> String {
        guard !value.isEmpty else { return "" }
        return String(decoding: escapeTextBytes(value), as: UTF8.self)
    }

    /// Escapes a double-quoted HTML5 attribute value (`&`, `<`, `>`, `"`, `'`), returning UTF-8 bytes.
    public static func escapeAttributeBytes(_ value: String) -> [UInt8] {
        guard !value.isEmpty else { return [] }
        var sink = ByteSink(capacity: value.utf8.count)
        sink.appendEscapedHTMLAttribute(value)
        return sink.finish()
    }

    /// Escapes a double-quoted HTML5 attribute value (`&`, `<`, `>`, `"`, `'`), returning a `String`.
    public static func escapeAttribute(_ value: String) -> String {
        guard !value.isEmpty else { return "" }
        return String(decoding: escapeAttributeBytes(value), as: UTF8.self)
    }
}
