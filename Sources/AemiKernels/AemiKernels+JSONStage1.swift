internal import CAemiKernels

// swiftlint:disable:next extension_access_modifier
extension AemiKernels {
    /// simdjson-style Stage-1 SIMD structural indexer for strict RFC 8259 JSON: scans
    /// `base[0 ..< count]` 64 bytes at a time (NEON / AVX2 / SSE2 / scalar) and writes the byte
    /// offsets (`origin + i`) of every structural character outside strings (`{ } [ ] : ,`), every
    /// opening `"`, and the first byte of every unquoted scalar run into `out[0 ..< capacity]`.
    /// `state` carries 3 bits across chunked calls (initialize to 0); returns `(written, consumed)`.
    @unsafe
    public static func jsonStage1(
        base: UnsafePointer<UInt8>,
        count: Int,
        origin: UInt32,
        out: UnsafeMutablePointer<UInt32>,
        capacity: Int,
        state: inout UInt8,
        backend: Backend = .fastest
    ) -> (written: Int, consumed: Int) {
        guard count > 0, capacity > 0 else { return (0, 0) }
        var consumed = 0
        let written: Int
        if case .scalar = backend {
            written = unsafe aemi_json_stage1_scalar(base, count, origin, out, capacity, &state, &consumed)
        } else {
            written = unsafe aemi_json_stage1(base, count, origin, out, capacity, &state, &consumed)
        }
        return (written, consumed)
    }
}
