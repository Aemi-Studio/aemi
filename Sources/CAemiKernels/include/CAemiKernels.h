//
//  CAemiKernels.h
//  CAemiKernels
//
//  Runtime-dispatched SIMD byte kernels for the AD* family, behind the pure-Swift `AemiKernels`
//  facade. Each public kernel picks the widest ISA available on THIS CPU at runtime (detected once
//  and cached): AVX2 / SSE4.2 / SSE2 on x86-64, NEON on arm64, portable scalar elsewhere. Every
//  backend agrees byte-for-byte with the portable scalar reference (the differential-test oracle),
//  and every explicitly-named backend self-guards: it falls back to a supported path when its CPU
//  feature is unavailable, so a test may call e.g. `_avx2` on an arm64 host without trapping.
//
//  Design mirrors HTTP's `CCRC32` (per-function `__attribute__((target(...)))` + `pthread_once`
//  one-time init), extended with the RUNTIME feature probe that CCRC32 omits (it assumes ARMv8 CRC).
//

#ifndef CAEMIKERNELS_H
#define CAEMIKERNELS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - CPU feature tier

/// The ISA tiers a kernel can dispatch to, in ascending capability. The x86 and arm64 ladders are
/// disjoint; `aemi_kernels_isa()` returns exactly one, resolved once per process from the host CPU.
typedef enum {
    AEMI_ISA_SCALAR = 0,   ///< No SIMD (unknown arch, or a deliberately-forced scalar run).
    AEMI_ISA_X86_SSE2,     ///< x86-64 baseline (always present on x86-64).
    AEMI_ISA_X86_SSE42,    ///< + SSSE3/SSE4.2 (pshufb, byte compares). Rosetta 2 tops out here.
    AEMI_ISA_X86_AVX2,     ///< + AVX2 + BMI2 (256-bit lanes).
    AEMI_ISA_X86_AVX512,   ///< + AVX-512F/BW (512-bit lanes; length-gated, opt-in).
    AEMI_ISA_ARM_NEON,     ///< arm64 baseline (AdvSIMD, always present on arm64).
    AEMI_ISA_ARM_DOTPROD,  ///< + FEAT_DotProd.
    AEMI_ISA_ARM_I8MM      ///< + FEAT_I8MM (absent on Apple M1).
} aemi_isa_t;

/// The ISA tier selected for this CPU. Resolved once (thread-safe via `pthread_once`) and cached;
/// subsequent calls are a plain load. Value is one of `aemi_isa_t`.
int aemi_kernels_isa(void);

/// 1 on arm64 when the CPU has both the CRC32 and the PMULL (crypto) instructions, which `aemi_crc32c_update` needs;
/// resolved with the ISA tier. Always 0 off arm64.
int aemi_kernels_has_crc32_pmull(void);

/// A human-readable name of the selected tier (for logging / benchmarks), e.g. "avx2", "neon+dotprod".
const char *aemi_kernels_backend(void);

// MARK: - ASCII fold (A–Z → a–z)

/// Copy `src[0..<len]` into `dst`, lowercasing ASCII uppercase (0x41–0x5A) and leaving every other
/// byte (including non-ASCII) unchanged. `dst` may equal `src` (in-place); otherwise the ranges must
/// not overlap. Picks the widest available backend.
void aemi_fold_ascii(uint8_t *dst, const uint8_t *src, size_t len);

/// Named backends — each self-guards (falls back if its feature is absent). For differential tests.
void aemi_fold_ascii_scalar(uint8_t *dst, const uint8_t *src, size_t len);
void aemi_fold_ascii_sse2(uint8_t *dst, const uint8_t *src, size_t len);
void aemi_fold_ascii_avx2(uint8_t *dst, const uint8_t *src, size_t len);
void aemi_fold_ascii_neon(uint8_t *dst, const uint8_t *src, size_t len);

// MARK: - JSON-style string-stop scan

/// Index of the first byte in `buf[0..<len]` that a JSON/wire string scanner must stop on — i.e. the
/// first byte that is NOT a "plain" ASCII content byte. A byte `b` is plain iff
/// `0x20 <= b <= 0x7F && b != quote && b != escape`; the scan stops on any control byte (`b < 0x20`),
/// any non-ASCII byte (`b >= 0x80`), the `quote`, or the `escape`. Returns `len` if the whole buffer
/// is plain content. This matches AemiJSON's `stringStopMask` (`lessThan(0x20) | nonASCII | ==quote |
/// ==escape`). Picks the widest available backend.
size_t aemi_index_of_string_stop(const uint8_t *buf, size_t len, uint8_t quote, uint8_t escape);

/// Named backends — each self-guards. For differential tests.
size_t aemi_index_of_string_stop_scalar(const uint8_t *buf, size_t len, uint8_t quote, uint8_t escape);
size_t aemi_index_of_string_stop_sse2(const uint8_t *buf, size_t len, uint8_t quote, uint8_t escape);
size_t aemi_index_of_string_stop_avx2(const uint8_t *buf, size_t len, uint8_t quote, uint8_t escape);
size_t aemi_index_of_string_stop_neon(const uint8_t *buf, size_t len, uint8_t quote, uint8_t escape);

// MARK: - First byte in a small literal set

/// Index of the first byte in `buf[0..<len]` equal to any of `n0..n4`, or `len` if none. Repeat a
/// needle to use fewer than five (e.g. pass `n3 = n4 = n0` for a 3-byte set). The primitive an HTML
/// escaper uses to jump to the next `& < >` (+ `" '`). Picks the widest available backend.
size_t aemi_index_of_any5(
    const uint8_t *buf, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);
size_t aemi_index_of_any5_scalar(
    const uint8_t *buf, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);

// MARK: - First byte in any set (two nibble tables)

/// Index of the first byte `b` in `buf[0..<len]` with `lo[b & 15] & hi[b >> 4] != 0`, or `len` if none. The two 16-byte tables encode a set of bytes (a Teddy- or
/// simdjson-style classification): a set of up to eight distinct "rows" (the lower nibbles that occur with one upper nibble) is exact, which is how a tokenizer's
/// special characters usually fall; the Swift facade builds the tables and refuses a set that does not fit. Picks the widest available backend.
size_t aemi_index_of_set(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);
size_t aemi_index_of_set_scalar(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);
/// Index of the first byte `b` of `buf[0..<len]` the set does NOT hold (`lo[b & 15] & hi[b >> 4] == 0`), or `len`: the end of a run
/// of the set's bytes (spaces, digits, key bytes). Same tables and backends as `aemi_index_of_set`.
size_t aemi_index_not_in_set(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);
size_t aemi_index_not_in_set_scalar(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);

// MARK: - Every position of either of two bytes

/// Writes `base + i` to `out` for each `i` with `buf[i] == a || buf[i] == b`, in order, at most `cap` of them, and returns how
/// many it wrote; `*consumed` is the length of the prefix of `buf` whose every hit was written (`len` unless `out` filled up),
/// where a caller resumes with fresh room. Positions are 32-bit: a caller keeps `base + len` below 2^32. Picks the widest
/// available backend.
size_t aemi_positions_of_either(
    const uint8_t *buf, size_t len, uint8_t a, uint8_t b, uint32_t base, uint32_t *out, size_t cap, size_t *consumed);
size_t aemi_positions_of_either_scalar(
    const uint8_t *buf, size_t len, uint8_t a, uint8_t b, uint32_t base, uint32_t *out, size_t cap, size_t *consumed);

/// simdjson-style Stage-1 SIMD structural indexer for strict RFC 8259 JSON: scans `buf[0 ..< len]`
/// 64 bytes at a time and writes the byte offsets (`base + i`) of every structural character outside
/// strings (`{ } [ ] : ,`), every opening `"`, and the first byte of every unquoted scalar run into
/// `out[0 ..< cap]`. `state` carries 3 bits across chunked calls (initialize to 0); `*consumed` is
/// the number of bytes processed so callers can resume with fresh `out` space.
size_t aemi_json_stage1(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed);
size_t aemi_json_stage1_scalar(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed);

// MARK: - First non-ASCII byte (ASCII-run skip)

/// Index of the first byte in `buf[0..<len]` with the high bit set (`>= 0x80`), or `len` if every
/// byte is ASCII. The primitive an incremental UTF-8 validator uses to skip long ASCII runs before
/// falling to per-scalar multi-byte checking. Picks the widest available backend.
size_t aemi_index_of_nonascii(const uint8_t *buf, size_t len);
size_t aemi_index_of_nonascii_scalar(const uint8_t *buf, size_t len);
size_t aemi_index_of_nonascii_sse2(const uint8_t *buf, size_t len);
size_t aemi_index_of_nonascii_avx2(const uint8_t *buf, size_t len);
size_t aemi_index_of_nonascii_neon(const uint8_t *buf, size_t len);

// MARK: - Printable-text validation (control/DEL illegal, obs-text allowed)

/// Index of the first byte in `buf[0..<len]` that is NOT legal printable wire text, or `len` if all
/// legal. A byte is ILLEGAL iff it is a control byte below `min_allowed` (with an optional HTAB `0x09`
/// exception when `allow_tab`) OR it is DEL `0x7F`. Bytes `>= 0x80` (obs-text) are always legal.
/// RFC 9110 field-value: `min_allowed = 0x20, allow_tab = 1`; request-target: `0x21, 0`. Widest backend.
size_t aemi_first_disallowed_text(const uint8_t *buf, size_t len, uint8_t min_allowed, int allow_tab);
size_t aemi_first_disallowed_text_scalar(
    const uint8_t *buf, size_t len, uint8_t min_allowed, int allow_tab);

// MARK: - First control byte or literal (JSON escape-on-write scan)

/// Index of the first byte in `buf[0..<len]` that is a control byte (`< 0x20`) OR equal to any of
/// `n0..n4` (repeat a needle to use fewer), or `len` if none. Bytes `>= 0x80` are NOT stops (a JSON
/// serializer copies well-formed UTF-8 verbatim). The escape-on-write scan: `n0 = quote`, `n1 =
/// escape`, plus optional `/` and the HTML-unsafe `< > &`. Widest backend.
size_t aemi_index_of_control_or_any5(
    const uint8_t *buf, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);
size_t aemi_index_of_control_or_any5_scalar(
    const uint8_t *buf, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);

/// Fused copy-and-scan for string escaping (JSON, TOML, YAML, CSV, XML): copies clean bytes from
/// `src[0 ..< len]` into `dst` until the first control byte (`< 0x20`) or any of `n0..n4`, or
/// `len`. Returns the number of clean bytes copied (equal to `aemi_index_of_control_or_any5`).
///
/// Precondition: `dst` has at least `len` writable bytes and does not overlap `src`.
size_t aemi_copy_until_control_or_any5(
    uint8_t *dst, const uint8_t *src, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);
size_t aemi_copy_until_control_or_any5_scalar(
    uint8_t *dst, const uint8_t *src, size_t len, uint8_t n0, uint8_t n1, uint8_t n2, uint8_t n3, uint8_t n4);

// MARK: - Full UTF-8 validation (multibyte in-vector, simdjson/Lemire)

/// Byte offset of the first byte that is NOT part of well-formed UTF-8 (RFC 3629 — rejects invalid
/// leads, bad/short continuations, overlong encodings, surrogates U+D800–U+DFFF, and > U+10FFFF), or
/// `len` if the whole buffer is well-formed. Unlike an ASCII-skip validator this validates multi-byte
/// sequences IN-VECTOR (16/32 bytes per step) rather than one scalar at a time. Widest backend; the
/// exact first-invalid offset is found by a scalar rescan only on the (rare) invalid path.
size_t aemi_first_invalid_utf8(const uint8_t *buf, size_t len);
size_t aemi_first_invalid_utf8_scalar(const uint8_t *buf, size_t len);

// MARK: - CRC-32C, bit count, UTF-16LE ASCII prefix (promoted from MacFS, ADR 0020)

/// CRC-32C (Castagnoli, reflected) of `buf[0..<len]` continued from `crc`, with no pre- or post-inversion: the caller
/// chooses the seed and the final xor (ext4 and Btrfs metadata: seed ~0; Btrfs and iSCSI also invert the result).
/// arm64 with CRC and PMULL: eight 128-bit accumulators folded with PMULL from 256 bytes, `crc32cx` below; x86-64 with
/// SSE4.2: `crc32`; elsewhere a table. Every backend returns the same value.
uint32_t aemi_crc32c_update(uint32_t crc, const uint8_t *buf, size_t len);
uint32_t aemi_crc32c_update_scalar(uint32_t crc, const uint8_t *buf, size_t len);

/// The number of set bits in `buf[0..<len]` (allocation bitmaps). NEON `cnt`, or POPCNT-lowered words.
size_t aemi_bit_count(const uint8_t *buf, size_t len);
size_t aemi_bit_count_scalar(const uint8_t *buf, size_t len);

/// How many of the `count` UTF-16LE units at `units` (any alignment, `2 * count` bytes) are below 0x80 before the
/// first that is not, copying each as one byte into `ascii` (which holds `count` bytes). NEON: eight units per
/// `umaxv` check and `xtn` narrowing.
size_t aemi_utf16le_ascii_prefix(const uint8_t *units, size_t count, uint8_t *ascii);
size_t aemi_utf16le_ascii_prefix_scalar(const uint8_t *units, size_t count, uint8_t *ascii);

// MARK: - Hamming distance (popcount of XOR) — bit-vector similarity

/// The number of differing bits between `a[0..<len]` and `b[0..<len]` — `Σ popcount(a[i] ^ b[i])`, the
/// KNN / sign-quantized-embedding similarity primitive. The result is an exact integer, so every
/// backend (NEON `cnt`, x86 `popcnt`, scalar) returns the identical value. Widest backend.
size_t aemi_hamming_distance(const uint8_t *a, const uint8_t *b, size_t len);
size_t aemi_hamming_distance_scalar(const uint8_t *a, const uint8_t *b, size_t len);

/// Batched Hamming scan: for each of `count` `width`-byte vectors packed contiguously in `corpus`,
/// write its Hamming distance to `query` into `out[i]`. One runtime dispatch for the whole scan and
/// the query stays hot — the KNN-shortlist primitive (amortizes the per-call cost a single-pair loop
/// pays at small widths). `out` must hold `count` `uint32_t`s.
void aemi_hamming_scan(
    const uint8_t *query, const uint8_t *corpus, size_t width, size_t count, uint32_t *out);

// MARK: - Date parsing (byte-level, Foundation-free)

/// Parse the canonical UTC ISO-8601 timestamp `YYYY-MM-DDTHH:MM:SSZ` (exactly `len == 20` bytes) in
/// `buf` into seconds since the Unix epoch (1970-01-01 UTC), written to `*out`. Returns 1 on success, or
/// 0 to DEFER — for any other length/shape, an out-of-range field, a non-canonical spelling, the 1582
/// Gregorian-reform year, or a year < 1 — so the caller (which has a full date library) falls back and
/// the pair stays byte-identical to that library. Julian calendar before the 1582-10-15 reform,
/// Gregorian on/after (matching Foundation's `.iso8601`). Scalar: a fixed 20-byte parse does not amortize
/// a per-call SIMD dispatch, so this is tight portable C the compiler lowers to optimal arm64 / x86-64.
int aemi_parse_iso8601_utc(const uint8_t *buf, size_t len, int64_t *out);

// MARK: - Single-byte search

/// Index of the first byte in `buf[0..<len]` equal to `needle`, or `len` if absent. Routes to the
/// platform `memchr` (already vectorized in libc); the `_scalar` variant is the plain reference.
size_t aemi_index_of_byte(const uint8_t *buf, size_t len, uint8_t needle);
size_t aemi_index_of_byte_scalar(const uint8_t *buf, size_t len, uint8_t needle);

#ifdef __cplusplus
}
#endif


// MARK: - First position of any of a set of byte pairs (Teddy)

/// The size in bytes of a pair-set table: the low-nibble and high-nibble tables (16 bytes each) of the first byte, then of the second
/// byte of a pair. Entry `n` of a table is a bitmask of the buckets (0 to 7) that hold a pair whose byte has nibble `n`.
#define AEMI_PAIR_SET_TABLE_BYTES 64

/// The first position `i >= from` with `i + 1 < len` where `hay[i], hay[i + 1]` are accepted by a common bucket of `table`, or
/// `SIZE_MAX` when there is none. A candidate, not a certain pair: pairs that share a bucket accept each other's nibbles. A real pair is
/// never skipped. NEON on arm64, SSSE3 on x86-64 when present, else the scalar reference. Reads `hay[0 ..< len]` only.
size_t aemi_pair_set_find(const uint8_t *table, const uint8_t *hay, size_t len, size_t from);
/// The scalar reference of `aemi_pair_set_find`.
size_t aemi_pair_set_find_scalar(const uint8_t *table, const uint8_t *hay, size_t len, size_t from);
/// Writes every candidate (as in `aemi_pair_set_find`) from `from` on into `out`, ascending, at most `cap`, and returns how many. `*resume`
/// is where to continue: every candidate before it is written, none at or after it. The scan is complete when `*resume >= len`. It
/// always makes progress (`*resume > from`, or `*resume >= len`) when `cap >= 1`; a `cap` under 16 takes the scalar path. Writes only
/// `out[0 ..< cap]`; reads only `hay[0 ..< len]`.
size_t aemi_pair_set_candidates(
    const uint8_t *table, const uint8_t *hay, size_t len, size_t from, size_t *out, size_t cap, size_t *resume);

// MARK: - Base64 blocks

/// `tail` is `plus | slash << 8` when the alphabet is `A-Za-z0-9` followed by the symbols `plus` and `slash` (sextets 62 and 63), else 0.
/// arm64 ignores it (a `tbl` lookup serves any alphabet); x86-64 computes the symbols and so needs it, and runs the scalar reference when
/// it is 0.
///
/// Encodes whole blocks of `in[0 ..< len]` with `table` (the 64 symbols, indexed by sextet) into `out`, and returns how many input bytes it
/// consumed: always `len / 3 * 3`, every whole group. `out` has room for `len / 3 * 4` bytes. Padding, tails and
/// line wrapping are the caller's. NEON on arm64, SSSE3 or AVX2 on x86-64 when present, else the scalar reference.
size_t aemi_b64_encode_blocks(const uint8_t *table, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_b64_encode_blocks_scalar(const uint8_t *table, const uint8_t *in, size_t len, uint8_t *out);
/// Decodes the whole 4-symbol groups of `in[0 ..< len]` through `lut` (256 bytes: a byte's sextet, or a value >= 0x40 for a byte that
/// is not a symbol) into `out`, up to the first group holding such a byte, and returns 4 times the number of groups decoded. Every
/// backend returns exactly what the scalar reference returns (a vector block holding a bad byte is handed to it). `out` has room for
/// `len / 4 * 3` bytes; bytes past `consumed / 4 * 3` may be written. The caller decodes the rest and reports errors.
size_t aemi_b64_decode_blocks(const uint8_t *lut, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_b64_decode_blocks_scalar(const uint8_t *lut, const uint8_t *in, size_t len, uint8_t *out);
/// Encodes whole lines of `width` symbols (a multiple of 4; `width / 4 * 3` input bytes each), each followed by CR LF when `crlf`
/// else LF, while more input follows the line and the line fits in `out_cap`; returns the input consumed, `*written` the bytes
/// written. The rest of the input (at most one line's bytes when `out_cap` is the full encoded length) is the caller's.
size_t aemi_b64_encode_lines(const uint8_t *table, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out, size_t out_cap,
                            size_t width, int crlf, size_t *written);
size_t aemi_b64_encode_lines_scalar(const uint8_t *table, const uint8_t *in, size_t len, uint8_t *out, size_t out_cap, size_t width,
                                   int crlf, size_t *written);
/// Decodes whole lines of `in[0 ..< len]`, each exactly `width` symbols (a multiple of 4) followed by LF or CR LF, into `out` (room
/// for `out_cap` bytes), and returns the input consumed, line endings included; `*written` is the bytes decoded. It stops before the
/// first line that is anything else (shorter, longer, a symbol outside the alphabet, padding, a lone CR, the end of the input) or
/// whose bytes would pass `out_cap`, which the caller then decodes byte by byte. Bytes past `*written` but inside `out_cap` may be
/// written. `width` 0 or not a multiple of 4 decodes nothing.
size_t aemi_b64_decode_lines(const uint8_t *lut, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out, size_t out_cap,
                            size_t width, size_t *written);
size_t aemi_b64_decode_lines_scalar(const uint8_t *lut, const uint8_t *in, size_t len, uint8_t *out, size_t out_cap, size_t width,
                                   size_t *written);
/// The x86-64 backends by name, for differential tests and benchmarks. Each self-guards: without its feature, or with `tail` 0, it is the scalar
/// reference (as on every other architecture). The dispatchers choose AVX2, but SSSE3 in a process translated by Rosetta 2, where AVX2 is slower.
size_t aemi_b64_encode_blocks_ssse3(const uint8_t *table, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_b64_encode_blocks_avx2(const uint8_t *table, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_b64_decode_blocks_ssse3(const uint8_t *lut, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_b64_decode_blocks_avx2(const uint8_t *lut, uint16_t tail, const uint8_t *in, size_t len, uint8_t *out);

// MARK: - Hexadecimal

/// Writes the two digits of each byte of `in[0 ..< len]` (high nibble first; `upper` picks `A-F`, else `a-f`) to `out[0 ..< 2 * len]`.
/// NEON on arm64, AVX2 or SSSE3 on x86-64 (SSSE3 under Rosetta 2), else the scalar reference. `in` and `out` must not overlap.
void aemi_hex_encode(const uint8_t *in, size_t len, uint8_t *out, int upper);
/// Decodes the digit pairs of `in[0 ..< len]` (either case) into `out[0 ..< len / 2]`, up to the first pair holding a byte that is not
/// a hex digit, and returns 2 times the number of pairs decoded. Every backend returns exactly the scalar reference's answer; bytes
/// of `out` past `consumed / 2` may be written. `in` and `out` must not overlap.
size_t aemi_hex_decode(const uint8_t *in, size_t len, uint8_t *out);
void aemi_hex_encode_scalar(const uint8_t *in, size_t len, uint8_t *out, int upper);
size_t aemi_hex_decode_scalar(const uint8_t *in, size_t len, uint8_t *out);
/// The x86-64 backends by name; each self-guards (the scalar reference without its feature, and on other architectures).
void aemi_hex_encode_ssse3(const uint8_t *in, size_t len, uint8_t *out, int upper);
void aemi_hex_encode_avx2(const uint8_t *in, size_t len, uint8_t *out, int upper);
size_t aemi_hex_decode_ssse3(const uint8_t *in, size_t len, uint8_t *out);
size_t aemi_hex_decode_avx2(const uint8_t *in, size_t len, uint8_t *out);

// MARK: - Percent-coding

/// How many bytes of `buf[0 ..< len]` the set `lo`/`hi` holds (see `aemi_index_of_set`).
size_t aemi_count_in_set(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);
size_t aemi_count_in_set_scalar(const uint8_t *buf, size_t len, const uint8_t lo[16], const uint8_t hi[16]);
/// Copies `in[0 ..< len]` to `out`, each byte the set `lo`/`hi` holds written as `%XY` (uppercase), and returns the bytes written;
/// `out_cap` must be `len + 2 * aemi_count_in_set(...)`. Writes nothing at or past `out_cap`: returns SIZE_MAX instead.
size_t aemi_percent_encode(const uint8_t *in, size_t len, const uint8_t lo[16], const uint8_t hi[16], uint8_t *out, size_t out_cap);
size_t aemi_percent_encode_scalar(const uint8_t *in, size_t len, const uint8_t lo[16], const uint8_t hi[16], uint8_t *out,
                                 size_t out_cap);
/// Decodes `in[0 ..< len]` into `out` (room for `len` bytes): `%XY` (either case) to its byte, `+` to a space when `plus`, any other
/// byte unchanged. Returns the bytes written, or SIZE_MAX with `*bad` the offset of the first `%` not followed by two hex digits.
size_t aemi_percent_decode(const uint8_t *in, size_t len, uint8_t *out, int plus, size_t *bad);
size_t aemi_percent_decode_scalar(const uint8_t *in, size_t len, uint8_t *out, int plus, size_t *bad);

// MARK: - Byte-string search

/// What `aemi_find` returns when it stops early: every start before `*resume` is known not to match.
#define AEMI_FIND_GAVE_UP (SIZE_MAX - 1)

/// The first index of `needle[0 ..< nlen]` in `hay[0 ..< hlen]`, SIZE_MAX when absent (0 for an empty needle), or AEMI_FIND_GAVE_UP
/// when the candidates' comparisons pass a budget proportional to `hlen` (an adversarial input), with `*resume` the first start not
/// yet ruled out: the caller finishes with a linear-time search from there. Reads only `hay[0 ..< hlen]` and `needle[0 ..< nlen]`.
size_t aemi_find(const uint8_t *hay, size_t hlen, const uint8_t *needle, size_t nlen, size_t *resume);
/// The x86-64 backends by name, for tests (AVX2 falls back to SSE2 without the feature; on other architectures both are `aemi_find`).
size_t aemi_find_avx2(const uint8_t *hay, size_t hlen, const uint8_t *needle, size_t nlen, size_t *resume);
size_t aemi_find_sse2(const uint8_t *hay, size_t hlen, const uint8_t *needle, size_t nlen, size_t *resume);
/// The plain reference: every start, byte by byte (quadratic in the worst case; for tests).
size_t aemi_find_scalar(const uint8_t *hay, size_t hlen, const uint8_t *needle, size_t nlen);

/// IEEE 802.3 / ISO-HDLC / gzip CRC-32 (RFC 1952 §8, reflected polynomial 0xEDB88320), raw update.
/// Same raw-state contract as `aemi_crc32c_update`: start at `0xFFFFFFFFu`, fold chunks, then XOR with `0xFFFFFFFFu`.
uint32_t aemi_crc32_ieee_update(uint32_t crc, const uint8_t *buf, size_t len);
uint32_t aemi_crc32_ieee_update_scalar(uint32_t crc, const uint8_t *buf, size_t len);

/// Applies a repeating 4-byte XOR mask in place (`buf[i] ^= mask[i & 3]`), NEON/SSE2 vectorized (64 B/iter).
/// Used by RFC 6455 WebSocket frame masking/unmasking and other 32-bit repeating-key transforms.
void aemi_xor_mask4(uint8_t *buf, size_t len, const uint8_t mask[4]);
void aemi_xor_mask4_scalar(uint8_t *buf, size_t len, const uint8_t mask[4]);

/// XOR-accumulates `src[0..<len]` into `dst[0..<len]` in place (`dst[i] ^= src[i]`), vectorized
/// with NEON (64 B/iter on arm64) and SSE2 (64 B/iter on x86-64). Used for XOR-FEC parity
/// generation/recovery, RAID/erasure parity, and delta masking. `dst` and `src` must not overlap.
void aemi_xor_accumulate(uint8_t *dst, const uint8_t *src, size_t len);
void aemi_xor_accumulate_scalar(uint8_t *dst, const uint8_t *src, size_t len);


// MARK: - Dense vector math (fp32 & int8 embeddings)

/// Single-precision dot product of `a[0..<len]` and `b[0..<len]`. Runtime-dispatched (NEON on arm64,
/// AVX2+FMA / SSE2 on x86-64, scalar fallback). Returns 0 for `len == 0`.
float aemi_dot_f32(const float *a, const float *b, size_t len);
float aemi_dot_f32_scalar(const float *a, const float *b, size_t len);

/// Squared L2 norm (`Σ a[i]^2`) of `a[0..<len]`. Returns 0 for `len == 0`.
float aemi_l2_norm_sq_f32(const float *a, size_t len);
float aemi_l2_norm_sq_f32_scalar(const float *a, size_t len);

/// Scales `src[0..<len]` by `scale` into `dst[0..<len]`. `dst == src` (in-place) is allowed; partial
/// overlap is undefined.
void aemi_scale_f32(float *dst, const float *src, size_t len, float scale);
void aemi_scale_f32_scalar(float *dst, const float *src, size_t len, float scale);

/// Mixed-precision dot product of full-precision `query[0..<len]` and signed `int8_t` `quantized[0..<len]`.
/// Used for quantized embedding rescoring (`AemiSearch`). Returns 0 for `len == 0`.
float aemi_dot_i8_f32(const float *query, const int8_t *quantized, size_t len);
float aemi_dot_i8_f32_scalar(const float *query, const int8_t *quantized, size_t len);

/// Symmetric Gram matrix `C = A * A^T` for row-major `A` of shape `count x dims` (`C` is `count x count`,
/// row-major). Computes the upper triangle with a 4x4 register-blocked SIMD micro-kernel and mirrors it
/// to the lower triangle. `count == 0` or `dims == 0` zeroes `C` (when `count > 0`).
void aemi_gram_f32(const float *a, size_t count, size_t dims, float *out);
void aemi_gram_f32_scalar(const float *a, size_t count, size_t dims, float *out);

/// Signed `int8 x int8 -> int32` dot product (`ARMv8.2 SDOT vdotq_s32` / AVX2 / scalar).
int32_t aemi_dot_i8_i8(const int8_t *a, const int8_t *b, size_t len);
int32_t aemi_dot_i8_i8_scalar(const int8_t *a, const int8_t *b, size_t len);

/// In-place unnormalized Fast Walsh-Hadamard Transform for power-of-2 `len >= 2` (NEON / SSE2 / scalar).
/// Divide by `sqrt(len)` to obtain an orthogonal transformation (used by RaBitQ rotation).
void aemi_fwht_f32(float *data, size_t len);
void aemi_fwht_f32_scalar(float *data, size_t len);

/// RaBitQ 4-bit query bit-plane x 1-bit corpus inner-product batch scan (Gao & Long, SIGMOD 2024/2025).
/// `q_planes` has `4 * width` bytes (bit-planes 0..3); `corpus` has `count * width` bytes; writes `count`
/// exact integer sums `sum_{b=0..3} (1<<b) * popcount(q_plane[b] & corpus[v])` into `out`.
void aemi_rabitq_scan4(const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out);
void aemi_rabitq_scan4_scalar(const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out);

/// Per-row bit popcount for `count` packed binary codes of `width` bytes each (used by asymmetric BBQ/RaBitQ).
void aemi_row_popcount(const uint8_t *corpus, size_t width, size_t count, uint16_t *out);
void aemi_row_popcount_scalar(const uint8_t *corpus, size_t width, size_t count, uint16_t *out);

// MARK: - Adler-32 (RFC 1950 §2.2)

/// Vectorized Adler-32 raw update (NEON / AVX2 / SSSE3 / scalar), seeded at 1 for empty input.
uint32_t aemi_adler32_update(uint32_t adler, const uint8_t *buf, size_t len);
uint32_t aemi_adler32_update_scalar(uint32_t adler, const uint8_t *buf, size_t len);

// MARK: - CSV Stage-1 structural indexer (RFC 4180)

#define AEMI_CSV_ALL_STRUCTURAL 0u
#define AEMI_CSV_UNQUOTED_ONLY 1u

/// 64-byte SIMD CSV Stage-1 structural indexer (NEON / AVX2 / SSE2 / scalar): writes byte offsets
/// (`base + i`) into `out[0 ..< cap]`, tracking cross-block `*in_quote` (0/1) and writing bytes
/// consumed into `*consumed`.
size_t aemi_csv_stage1(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed);
size_t aemi_csv_stage1_scalar(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed);

// MARK: - SwissTable 16-way SIMD control-byte match

/// Returns a 16-bit bitmask where bit `i` is 1 iff `ctrl[i] == tag` (NEON / SSE2 / scalar).
uint16_t aemi_swiss_match16(const uint8_t ctrl[16], uint8_t tag);
uint16_t aemi_swiss_match16_scalar(const uint8_t ctrl[16], uint8_t tag);

// MARK: - Compiler-proof constant-time equality & secure zeroization

/// Constant-time comparison of `len` bytes at `a` and `b`; returns 1 iff equal, 0 otherwise.
/// Uses an inline-asm optimizer barrier so LLVM cannot lower the loop to a short-circuit branch.
int aemi_ct_memeq(const uint8_t *a, const uint8_t *b, size_t len);

/// Securely zeros `len` bytes at `buf` using `memset_s` / `explicit_bzero` / volatile barrier so
/// dead-store elimination cannot elide secret wipes before deallocation.
void aemi_secure_zero(void *buf, size_t len);

// MARK: - SIMD UTF-16LE -> UTF-8 transcoding (simdutf, Muła & Lemire, SPE 2022)

/// Transcodes `unit_count` UTF-16LE code units (2 * `unit_count` bytes at `src`) into `dst[0..<dst_cap]`.
/// Returns bytes written (>= 0), `-1` on invalid surrogate, or `-2` if `dst_cap` is too small.
int64_t aemi_utf16le_to_utf8(const uint8_t *src, size_t unit_count, uint8_t *dst, size_t dst_cap);
int64_t aemi_utf16le_to_utf8_scalar(const uint8_t *src, size_t unit_count, uint8_t *dst, size_t dst_cap);

// MARK: - SIMD packed LEB128 uint32 varint batch decoding (Masked VByte, Lemire et al.)

/// Decodes consecutive LEB128 uint32 varints from `src[0..<src_len]` into `out[0..<out_cap]`.
/// Sets `*out_consumed` to bytes read and returns values decoded (>= 0), or `-1` on truncated/overflowing varint.
int64_t aemi_varint_decode_u32(
    const uint8_t *src, size_t src_len, uint32_t *out, size_t out_cap, size_t *out_consumed
);
int64_t aemi_varint_decode_u32_scalar(
    const uint8_t *src, size_t src_len, uint32_t *out, size_t out_cap, size_t *out_consumed
);

// MARK: - TurboQuant / Extended RaBitQ SIMD kernels (bit-exact WHT, nibble-LUT, ARMv8.6 i8mm SMMLA)

/// Returns 1 when the host CPU supports ARMv8.6 i8mm (`SMMLA`) instructions, 0 otherwise.
int aemi_tq_has_i8mm(void);

/// Bit-exact normalized Walsh-Hadamard block transform (`block >= 8`, power of 2):
/// applies the in-place WHT butterfly and multiplies every lane by `inv_sqrt_block`.
/// SIMD paths produce IEEE-754 bit-identical output to `_scalar`.
void aemi_wht_block_f32(float *data, size_t block, float inv_sqrt_block);
void aemi_wht_block_f32_scalar(float *data, size_t block, float inv_sqrt_block);

/// Bounds-checked permutation gather with optional scale and sign flip:
/// mode 0: `dst[i] = src[perm[i]]`
/// mode 1: `dst[i] = src[perm[i]] * signs[i]`
/// mode 2: `dst[i] = (src[perm[i]] * inv_scale) * signs[i]`
/// Returns 0 on success, -1 if any `perm[i] >= len` or a required pointer is NULL.
int aemi_permute_scale_f32(
    const float *src, const uint32_t *perm, const float *signs, float inv_scale,
    float *dst, size_t len, uint32_t mode
);
int aemi_permute_scale_f32_scalar(
    const float *src, const uint32_t *perm, const float *signs, float inv_scale,
    float *dst, size_t len, uint32_t mode
);

/// In-place conversion between sequential 32-vector blocked layout (`n_groups * 32` B/block)
/// and `vm8` layout (8 byte-groups x 32 vectors = 256-byte units for ARMv8.6 `SMMLA`).
/// `n_groups` must be a multiple of 8; `n_blocks` is `ceil(n_vectors / 32)`.
void aemi_tq_seq_to_vm8(uint8_t *blocked, size_t n_blocks, size_t n_groups);
void aemi_tq_vm8_to_seq(uint8_t *blocked, size_t n_blocks, size_t n_groups);

/// Scores `n_vectors` 4-bit TurboQuant vectors in sequential 32-vector blocked layout
/// (`n_groups = dim / 2`, low nibble = even dim, high nibble = odd dim) using quantized uint8
/// nibble LUTs (`luts[g * 32 ..< g * 32 + 16]` for even dim, `+16 ..< +32` for odd dim).
/// Writes `out[v] = (bias + scale * sum_g(lut_lo[lo] + lut_hi[hi])) * vec_scales[v]`.
/// When `mask != NULL`, skips any 32-vector block whose 32-bit mask word is 0 (masked-out slots write `-INFINITY`).
void aemi_tq_score_u4_lut(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);
void aemi_tq_score_u4_lut_scalar(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);

/// Scores `n_vectors` 4-bit TurboQuant vectors in `vm8` layout (`n_groups % 8 == 0`) using
/// ARMv8.6 `i8mm` `SMMLA` (`vqtbl1q_s8` + `vmmlaq_s32`) on capable CPUs, falling back to NEON/scalar.
/// `cent_i8[16]` maps 4-bit code `c` -> quantized int8 centroid. `q_even_i8[n_groups]` and
/// `q_odd_i8[n_groups]` hold the int8-quantized rotated query coordinates (even/odd dims).
/// Writes `out[v] = (q_scale * (float)int32_dot) * vec_scales[v]`.
void aemi_tq_score_u4_smmla(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q_even_i8, const int8_t *q_odd_i8, size_t n_groups,
    float q_scale, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);
void aemi_tq_score_u4_smmla_scalar(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q_even_i8, const int8_t *q_odd_i8, size_t n_groups,
    float q_scale, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);

/// Scores TWO queries simultaneously against `n_vectors` 4-bit `vm8` codes in ONE memory sweep using
/// both rows of ARMv8.6 `i8mm` `SMMLA` (2x2 matrix tile: row 0 = query 0, row 1 = query 1).
/// `out0[0..<n_vectors]` and `out1[0..<n_vectors]` receive the respective query scores.
void aemi_tq_score_u4_smmla_batch2(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q0_even_i8, const int8_t *q0_odd_i8, float q0_scale,
    const int8_t *q1_even_i8, const int8_t *q1_odd_i8, float q1_scale,
    size_t n_groups, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out0, float *out1
);
void aemi_tq_score_u4_smmla_batch2_scalar(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q0_even_i8, const int8_t *q0_odd_i8, float q0_scale,
    const int8_t *q1_even_i8, const int8_t *q1_odd_i8, float q1_scale,
    size_t n_groups, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out0, float *out1
);

/// Scores `n_vectors` 2-bit TurboQuant vectors in sequential 32-vector blocked layout
/// (`n_groups = dim / 4`, low nibble = pair `(4g, 4g+1)`, high nibble = pair `(4g+2, 4g+3)`).
/// `luts[g * 32 ..< g * 32 + 16]` maps low nibble `c0 | (c1 << 2)` -> uint8 pair sum;
/// `luts[g * 32 + 16 ..< g * 32 + 32]` maps high nibble `c2 | (c3 << 2)` -> uint8 pair sum.
void aemi_tq_score_u2_lut(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);
void aemi_tq_score_u2_lut_scalar(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
);

/// Masked 1-bit MSB sign-plane scan (4-bit query bit-planes x 1-bit corpus signs, `width = dim / 8`).
/// When `mask != NULL`, skips any 64-vector word whose mask is 0 and sets masked-out entries to 0.
void aemi_tq_scan_sign1(
    const uint8_t *q_planes, const uint8_t *sign_corpus, size_t width,
    size_t n_vectors, const uint64_t *mask, uint32_t *out
);
void aemi_tq_scan_sign1_scalar(
    const uint8_t *q_planes, const uint8_t *sign_corpus, size_t width,
    size_t n_vectors, const uint64_t *mask, uint32_t *out
);

/// Exact float32 shortlist rescoring for 4-bit (`bits == 4`, `n_groups = dim / 2`, `is_vm8` 0 or 1)
/// or 2-bit (`bits == 2`, `n_groups = dim / 4`, `is_vm8 == 0`) candidate indices `candidates[0..<n_cand]`.
/// `q_rot[0..<dim]` is the rotated float32 query; `centroids[0..<(1<<bits)]` is the float32 codebook.
/// Writes `out[i] = dot(q_rot, x_hat(candidates[i])) * vec_scales[candidates[i]]`.
void aemi_tq_rescore_f32(
    const uint8_t *blocked_codes, size_t n_groups, uint32_t bits, uint32_t is_vm8,
    const float *q_rot, const float *centroids, const float *vec_scales,
    size_t n_vectors, const uint32_t *candidates, size_t n_cand, float *out
);

// MARK: - Fused HTML5 text & attribute escaping (ignores control bytes < 0x20)

/// Escapes HTML text (`&`, `<`, `>`) from `src[0..<src_len]` directly into `dst[0..<dst_cap]`.
/// Does NOT stop on ASCII control bytes (`\n`, `\t`, `\r`). Writes at most `dst_cap` bytes, stores
/// the exact number of input bytes consumed into `*consumed`, and returns the number of bytes written.
/// To make guaranteed forward progress on every input byte, pass `dst_cap >= 5`.
size_t aemi_escape_html_text(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_text_scalar(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_text_neon(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_text_sse2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_text_avx2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);

/// Escapes HTML double-quoted attribute values (`&`, `<`, `>`, `"`, `'`) from `src[0..<src_len]`
/// directly into `dst[0..<dst_cap]`. Writes at most `dst_cap` bytes, stores input bytes consumed
/// into `*consumed`, and returns output bytes written. Pass `dst_cap >= 6` for guaranteed progress.
size_t aemi_escape_html_attr(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_attr_scalar(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_attr_neon(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_attr_sse2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);
size_t aemi_escape_html_attr_avx2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed);

// MARK: - Fused 64-bit bitset AND/OR + popcount (RoaringBitmap containers)

/// Computes `dst[i] = a[i] & b[i]` for `i in 0..<word_count` and returns the total popcount of `dst`
/// in a single SIMD pass. `dst` may alias `a` or `b`.
size_t aemi_bitset_and_popcnt_u64(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_and_popcnt_u64_scalar(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_and_popcnt_u64_neon(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_and_popcnt_u64_avx2(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);

/// Computes `dst[i] = a[i] | b[i]` for `i in 0..<word_count` and returns the total popcount of `dst`
/// in a single SIMD pass. `dst` may alias `a` or `b`.
size_t aemi_bitset_or_popcnt_u64(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_or_popcnt_u64_scalar(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_or_popcnt_u64_neon(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);
size_t aemi_bitset_or_popcnt_u64_avx2(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count);

// MARK: - Batch RGBA8 -> OKLab float32 conversion (LUT + SIMD FMA + Halley cbrt)

/// Converts `pixel_count` interleaved RGBA8 pixels (`rgba[0 ..< pixel_count * 4]`) into Björn
/// Ottosson's OKLab color space in Structure-of-Arrays float32 layout (`out_l`, `out_a`, `out_b`).
void aemi_rgba8_to_oklab_f32(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b);
void aemi_rgba8_to_oklab_f32_scalar(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b);
void aemi_rgba8_to_oklab_f32_neon(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b);
void aemi_rgba8_to_oklab_f32_avx2(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b);

#ifdef __cplusplus
}
#endif

#endif /* CAEMIKERNELS_H */
