internal import CAemiKernels

extension AemiKernels {
    /// Escapes HTML5 text (`&`, `<`, `>`) directly from `src` into `dst` without stopping on
    /// control bytes (`\n`, `\t`, `\r`). Returns `(written, consumed)`.
    ///
    /// - Precondition: `dst` has at least `dstCap` writable bytes and `src` has `srcLen` readable bytes.
    ///   Pass `dstCap >= 5` to guarantee forward progress on every input byte.
    @unsafe
    public static func escapeHTMLText(
        dst: UnsafeMutablePointer<UInt8>,
        dstCap: Int,
        src: UnsafePointer<UInt8>,
        srcLen: Int
    ) -> (written: Int, consumed: Int) {
        guard dstCap > 0, srcLen > 0 else { return (0, 0) }
        var consumed = 0
        let written = unsafe aemi_escape_html_text(dst, dstCap, src, srcLen, &consumed)
        return (written, consumed)
    }

    /// Scalar reference oracle for ``escapeHTMLText(dst:dstCap:src:srcLen:)`` (for differential tests).
    @unsafe
    public static func escapeHTMLTextScalar(
        dst: UnsafeMutablePointer<UInt8>,
        dstCap: Int,
        src: UnsafePointer<UInt8>,
        srcLen: Int
    ) -> (written: Int, consumed: Int) {
        guard dstCap > 0, srcLen > 0 else { return (0, 0) }
        var consumed = 0
        let written = unsafe aemi_escape_html_text_scalar(dst, dstCap, src, srcLen, &consumed)
        return (written, consumed)
    }

    /// Escapes HTML5 double-quoted attribute values (`&`, `<`, `>`, `"`, `'`) directly from `src`
    /// into `dst` without stopping on control bytes. Returns `(written, consumed)`.
    ///
    /// - Precondition: Pass `dstCap >= 6` to guarantee forward progress on every input byte.
    @unsafe
    public static func escapeHTMLAttribute(
        dst: UnsafeMutablePointer<UInt8>,
        dstCap: Int,
        src: UnsafePointer<UInt8>,
        srcLen: Int
    ) -> (written: Int, consumed: Int) {
        guard dstCap > 0, srcLen > 0 else { return (0, 0) }
        var consumed = 0
        let written = unsafe aemi_escape_html_attr(dst, dstCap, src, srcLen, &consumed)
        return (written, consumed)
    }

    /// Scalar reference oracle for ``escapeHTMLAttribute(dst:dstCap:src:srcLen:)`` (for differential tests).
    @unsafe
    public static func escapeHTMLAttributeScalar(
        dst: UnsafeMutablePointer<UInt8>,
        dstCap: Int,
        src: UnsafePointer<UInt8>,
        srcLen: Int
    ) -> (written: Int, consumed: Int) {
        guard dstCap > 0, srcLen > 0 else { return (0, 0) }
        var consumed = 0
        let written = unsafe aemi_escape_html_attr_scalar(dst, dstCap, src, srcLen, &consumed)
        return (written, consumed)
    }
}
