internal import AemiKernels

extension ByteSink {
    /// Up to five byte needles for ``appendEscaped(_:stopAt:escape:)``.
    public struct StopBytes: Sendable, Hashable {
        public let b0: UInt8
        public let b1: UInt8
        public let b2: UInt8
        public let b3: UInt8
        public let b4: UInt8

        public init(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) {
            self.b0 = b0
            self.b1 = b1
            self.b2 = b2
            self.b3 = b3
            self.b4 = b4
        }
    }

    /// Fused zero-allocation SIMD scan-and-escape directly into this sink's buffer.
    ///
    /// Copies clean runs from `source` directly into `self` via `AemiKernels.copyUntilControlOrAny`
    /// without allocating intermediate byte arrays; for every byte that is a control byte (`< 0x20`)
    /// or matches one of `needles`, invokes `escape(byte, &self)`.
    @safe
    public mutating func appendEscaped(
        _ source: UnsafeBufferPointer<UInt8>,
        stopAt needles: StopBytes,
        escape: (UInt8, inout ByteSink) -> Void
    ) {
        guard let base = source.baseAddress, !source.isEmpty else { return }
        let total = source.count
        reserveAdditional(total)
        var offset = 0
        while offset < total {
            let remaining = total - offset
            var copied = 0
            unsafe appendWriting(maxCount: remaining) { dst in
                copied = unsafe AemiKernels.copyUntilControlOrAny(
                    dst: dst,
                    src: base.advanced(by: offset),
                    count: remaining,
                    needles.b0,
                    needles.b1,
                    needles.b2,
                    needles.b3,
                    needles.b4
                )
                return copied
            }
            offset += copied
            guard offset < total else { break }
            let special = unsafe base[offset]
            offset += 1
            escape(special, &self)
        }
    }

    /// Escapes HTML text content (`&`, `<`, `>`) directly into `self` in a single fused SIMD pass
    /// (`aemi_escape_html_text`, zero intermediate copies, zero false stops on `\n`/`\t`/`\r`).
    @safe
    public mutating func appendEscapedHTMLText(_ text: String) {
        var text = text
        text.withUTF8 { buf in
            appendEscapedHTMLText(buf)
        }
    }

    /// Escapes HTML text content (`&`, `<`, `>`) from a contiguous UTF-8 buffer directly into `self`
    /// in a single fused SIMD pass (`aemi_escape_html_text`).
    @safe
    public mutating func appendEscapedHTMLText(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        let total = bytes.count
        var offset = 0
        while offset < total {
            let remaining = total - offset
            let cap = max(remaining + 32, 64)
            var consumed = 0
            unsafe appendWriting(maxCount: cap) { dst in
                let res = unsafe AemiKernels.escapeHTMLText(
                    dst: dst,
                    dstCap: cap,
                    src: base.advanced(by: offset),
                    srcLen: remaining
                )
                consumed = res.consumed
                return res.written
            }
            if consumed == 0 { break }
            offset += consumed
        }
    }

    /// Escapes a double-quoted HTML attribute value (`&`, `<`, `>`, `"`, `'`) directly into `self`
    /// in a single fused SIMD pass (`aemi_escape_html_attr`, zero intermediate copies).
    @safe
    public mutating func appendEscapedHTMLAttribute(_ text: String) {
        var text = text
        text.withUTF8 { buf in
            appendEscapedHTMLAttribute(buf)
        }
    }

    /// Escapes a double-quoted HTML attribute value (`&`, `<`, `>`, `"`, `'`) from a contiguous
    /// UTF-8 buffer directly into `self` in a single fused SIMD pass (`aemi_escape_html_attr`).
    @safe
    public mutating func appendEscapedHTMLAttribute(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        let total = bytes.count
        var offset = 0
        while offset < total {
            let remaining = total - offset
            let cap = max(remaining + 32, 64)
            var consumed = 0
            unsafe appendWriting(maxCount: cap) { dst in
                let res = unsafe AemiKernels.escapeHTMLAttribute(
                    dst: dst,
                    dstCap: cap,
                    src: base.advanced(by: offset),
                    srcLen: remaining
                )
                consumed = res.consumed
                return res.written
            }
            if consumed == 0 { break }
            offset += consumed
        }
    }
}
