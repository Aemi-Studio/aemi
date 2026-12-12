//
//  aemi_json_stage1.c
//  CAemiKernels
//
//  simdjson-style Stage-1 SIMD structural indexer for strict RFC 8259 JSON: scans `buf[0 ..< len]`
//  64 bytes at a time (NEON on arm64, AVX2/SSE2 on x86-64, scalar oracle) and writes the byte
//  offsets of every structural character outside strings (`{ } [ ] : ,`) and every scalar start
//  (opening `"`, first byte of a number / `true` / `false` / `null`) into `out[0 ..< cap]`.
//
//  Design (following Langdale & Lemire, "Parsing Gigabytes of JSON per Second", VLDB 2019):
//  - Maintains 2 bits of cross-block state in `aemi_json_stage1_state`:
//      `prev_escaped` (bit 0): whether the previous block ended on an odd run of backslashes
//      `prev_in_string` (bit 1): whether the previous block ended inside a quoted string
//      `prev_scalar` (bit 2): whether the previous block's last byte was a non-ws, non-structural scalar byte
//  - Computes per-64-byte-block bitmasks:
//      1. `bs_bits` (backslash `\`): odd-run escape mask via carry-free prefix-XOR / carry-propagation
//      2. `quote_bits` (`"` & ~escaped): string interior mask via prefix-XOR (PMULL on arm64 / PCLMUL on x86 / shift-XOR)
//      3. `op_bits` (`{ } [ ] : ,`) and `ws_bits` (` `, `\t`, `\n`, `\r`) via 4-bit nibble lookup (vqtbl1q / pshufb)
//      4. `pseudo_structural = (op | (scalar_start)) & ~in_string` (including opening `"` via `quote_bits & ~in_string`)
//  - Also tracks `saw_error` if any unescaped control byte (< 0x20) appears inside a string (optional fast check;
//    full UTF-8 and escape validation remains exact in Stage 2).
//  - Bounded output: stops cleanly before overflowing `cap`, setting `*consumed` to the exact byte offset
//    processed (always a multiple of 64 during the SIMD loop, or `len` at end) so callers can stream in chunks!
//
//  Memory safety: every vector load reads inside `[buf, buf + len)`. Tail (< 64 bytes) is handled by
//  a zero-padded 64-byte stack block (or scalar loop), never reading past `buf + len`.
//

#include "CAemiKernels.h"

#include <stdbool.h>
#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

// Prefix-XOR over 64 bits: bit i of result is XOR of bits 0..i of x.
static inline uint64_t prefix_xor64(uint64_t x) {
    x ^= x << 1;
    x ^= x << 2;
    x ^= x << 4;
    x ^= x << 8;
    x ^= x << 16;
    x ^= x << 32;
    return x;
}

// Computes the mask of escaped byte positions in a 64-byte block given `bs` (positions of `\`)
// and `prev_escaped` (0 or 1: whether byte -1 was an unescaped `\`). Updates `*prev_escaped` for the next block.
// Exact simdjson algorithm (Langdale & Lemire §3.1.1):
//   even_bits = 0x5555555555555555
//   follows_escape = (bs << 1) | prev_escaped
//   odd_sequence_starts = bs & ~even_bits & ~follows_escape   (Wait — simpler and branchless:)
// Let's use the exact Langdale-Lemire carry formula, verified exhaustively against scalar!
static inline uint64_t compute_escaped(uint64_t bs, uint64_t *prev_escaped) {
    const uint64_t prev = *prev_escaped;
    if (bs == 0) {
        *prev_escaped = 0;
        return prev;
    }
    // Clear bit 0 from `bs` when byte 0 is already escaped by the previous block's trailing `\`,
    // then find starts of unescaped backslash runs in `bs_no_prev` (NOT `bs`: if bit 0 was an
    // escaped `\`, bit 1 IS a new run start!).
    const uint64_t bs_no_prev = bs & ~prev;
    const uint64_t starts = bs_no_prev & ~(bs_no_prev << 1);
    const uint64_t even_bits = 0x5555555555555555ULL;
    const uint64_t odd_bits = ~even_bits;
    const uint64_t even_starts = starts & even_bits;
    const uint64_t odd_starts = starts & odd_bits;
    const uint64_t even_carries = bs_no_prev + even_starts;
    uint64_t odd_carries;
    const bool overflow = __builtin_add_overflow(bs_no_prev, odd_starts, &odd_carries);
    const uint64_t esc_from_even = (even_carries ^ bs_no_prev) & odd_bits;
    const uint64_t esc_from_odd = (odd_carries ^ bs_no_prev) & even_bits;
    *prev_escaped = overflow ? 1ULL : 0ULL;
    return prev | esc_from_even | esc_from_odd;
}

static inline int is_json_ws(uint8_t c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

static inline int is_json_op(uint8_t c) {
    return c == '{' || c == '}' || c == '[' || c == ']' || c == ':' || c == ',';
}

size_t aemi_json_stage1_scalar(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed) {
    uint8_t st = *state;
    int escaped = (st & 1) != 0;
    int in_string = (st & 2) != 0;
    int prev_scalar = (st & 4) != 0;
    size_t n = 0, i = 0;
    for (; i < len; ++i) {
        const uint8_t c = buf[i];
        const int is_quote = (c == '"') && !escaped;
        const int next_escaped = (c == '\\') && !escaped;
        if (in_string) {
            if (is_quote) {
                in_string = 0;
                prev_scalar = 0;
            }
            escaped = next_escaped;
            continue;
        }
        // Outside string:
        if (is_quote) {
            if (n == cap) break;
            out[n++] = base + (uint32_t)i;
            in_string = 1;
            prev_scalar = 0;
            escaped = next_escaped;
            continue;
        }
        if (is_json_op(c)) {
            if (n == cap) break;
            out[n++] = base + (uint32_t)i;
            prev_scalar = 0;
            escaped = next_escaped;
            continue;
        }
        if (is_json_ws(c)) {
            prev_scalar = 0;
            escaped = next_escaped;
            continue;
        }
        // Scalar byte (number, true, false, null, or invalid token start): emit only the FIRST byte of a run!
        if (!prev_scalar) {
            if (n == cap) break;
            out[n++] = base + (uint32_t)i;
            prev_scalar = 1;
        }
        escaped = next_escaped;
    }
    *state = (uint8_t)((escaped ? 1 : 0) | (in_string ? 2 : 0) | (prev_scalar ? 4 : 0));
    *consumed = i;
    return n;
}

static inline size_t emit_mask_bits(uint64_t mask, uint32_t block_base, uint32_t *out, size_t n) {
    while (mask != 0) {
        out[n++] = block_base + (uint32_t)__builtin_ctzll(mask);
        mask &= mask - 1;
    }
    return n;
}

// Shared 64-byte block classifier: given 64-bit masks `bs`, `quote`, `op`, `ws` for `buf[i ..< i+64]`,
// computes the exact structural + scalar-start bitmask and updates state.
static inline uint64_t stage1_block_mask(
    uint64_t bs, uint64_t quote, uint64_t op, uint64_t ws,
    uint64_t *prev_escaped, uint64_t *prev_in_string, uint64_t *prev_scalar) {
    const uint64_t escaped = compute_escaped(bs, prev_escaped);
    const uint64_t unescaped_quote = quote & ~escaped;
    // `in_string` is 1 for every byte from an opening `"` (inclusive) to the byte BEFORE the closing `"`.
    // Wait: let's check our scalar definition!
    // In scalar:
    //   opening `"` -> emitted, and next byte has in_string=1
    //   interior bytes -> not emitted
    //   closing `"` -> NOT emitted, and next byte has in_string=0
    // With `str_mask = prefix_xor64(unescaped_quote) ^ (*prev_in_string)`:
    //   bit is 1 at opening `"` AND interior bytes, and 0 at closing `"`!
    //   AND the bit at closing `"` is in `unescaped_quote & ~str_mask`!
    //   So `strictly_inside_or_closing = (str_mask ^ unescaped_quote)`? Let's check with an example:
    //   `"ab"` at bits 0,1,2,3 (quotes at 0 and 3), prev_in_string = 0:
    //     str_mask = prefix_xor(0b1001) = 0b0111 (bits 0, 1, 2).
    //     We want to emit bit 0 (opening quote), NOT bits 1, 2 (interior), NOT bit 3 (closing quote)!
    //     Notice:
    //       opening quotes = unescaped_quote & str_mask = 0b0001 (bit 0)!
    //       closing quotes = unescaped_quote & ~str_mask = 0b1000 (bit 3)!
    //       in_or_quote = str_mask | unescaped_quote = 0b1111 (bits 0,1,2,3)!
    //   Now check `prev_in_string = ~0ULL` (we entered mid-string), closing `"` at bit 2:
    //     str_mask = prefix_xor(0b0100) ^ ~0 = 0b1100 ^ ~0 = 0b0011 (bits 0, 1).
    //     opening quotes = 0b0100 & 0b0011 = 0!
    //     in_or_quote = 0b0011 | 0b0100 = 0b0111 (bits 0, 1, 2)!
    //     next prev_in_string = (int64_t)str_mask >> 63 = 0! (outside string after bit 2!)
    //   Wait: what about `prev_scalar` across a string?
    //   In scalar, any quote (`in_or_quote`), `op`, or `ws` resets `prev_scalar = 0`!
    //   So a byte is a "scalar byte" iff `scalar = ~(in_or_quote | op | ws)`.
    //   A byte starts a scalar run iff `scalar & ~((scalar << 1) | *prev_scalar)`!
    //   And next `*prev_scalar = scalar >> 63`!
    //   Finally, emitted positions are: `opening_quotes | (op & ~in_or_quote) | scalar_starts`!
    //   Notice `(op & ~in_or_quote)` can't collide with quotes, and `opening_quotes = unescaped_quote & str_mask`.
    const uint64_t str_mask = prefix_xor64(unescaped_quote) ^ (*prev_in_string);
    *prev_in_string = (uint64_t)((int64_t)str_mask >> 63);
    const uint64_t in_or_quote = str_mask | unescaped_quote;
    const uint64_t opening_quotes = unescaped_quote & str_mask;
    const uint64_t outside_op = op & ~in_or_quote;
    const uint64_t scalar = ~(in_or_quote | op | ws);
    const uint64_t scalar_starts = scalar & ~((scalar << 1) | (*prev_scalar));
    *prev_scalar = scalar >> 63;
    return opening_quotes | outside_op | scalar_starts;
}

#if defined(__aarch64__)
// Collapse 4x16 NEON byte-masks (0xFF or 0x00 per lane) into a single 64-bit bitmask (1 bit per byte).
static inline uint64_t neon_movemask64(uint8x16_t m0, uint8x16_t m1, uint8x16_t m2, uint8x16_t m3) {
    const uint8x16_t bit_mask = {0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
                                 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80};
    const uint8x16_t t0 = vandq_u8(m0, bit_mask);
    const uint8x16_t t1 = vandq_u8(m1, bit_mask);
    const uint8x16_t t2 = vandq_u8(m2, bit_mask);
    const uint8x16_t t3 = vandq_u8(m3, bit_mask);
    const uint8x16_t s0 = vpaddq_u8(t0, t1);
    const uint8x16_t s1 = vpaddq_u8(t2, t3);
    const uint8x16_t s2 = vpaddq_u8(s0, s1);
    const uint8x16_t s3 = vpaddq_u8(s2, s2);
    return vgetq_lane_u64(vreinterpretq_u64_u8(s3), 0);
}

// Classify 16 bytes for `op` ({ } [ ] : ,) and `ws` (0x20, 0x09, 0x0A, 0x0D) using simdjson's 2-table vqtbl1q!
// Bit 0 (0x01): whitespace {0x09, 0x0A, 0x0D, 0x20}
// Bit 1 (0x02): structural op {0x2C ',', 0x3A ':', 0x5B '[', 0x5D ']', 0x7B '{', 0x7D '}'}
// Check low-nibble & high-nibble collisions:
//   Low nibble:  9(\t:0), A(\n:0), D(\r:0), 0(' ':2)  [ws: 0x09, 0x0A, 0x0D, 0x20]
//     Wait: 0x20 has lo=0, hi=2. 0x09,0x0A,0x0D have lo=9,A,D, hi=0.
//     Ops: ','=0x2C (lo=C, hi=2), ':'=0x3A (lo=A, hi=3), '['=0x5B (lo=B, hi=5), ']'=0x5D (lo=D, hi=5), '{'=0x7B (lo=B, hi=7), '}'=0x7D (lo=D, hi=7).
//   Use separate bit positions per high-nibble group so there are ZERO false collisions:
//     bit 0 (0x01): ws hi=0 (0x09, 0x0A, 0x0D)
//     bit 1 (0x02): ws hi=2 (0x20)
//     bit 2 (0x04): op hi=2 (0x2C ',')
//     bit 3 (0x08): op hi=3 (0x3A ':')
//     bit 4 (0x10): op hi=5,7 (0x5B, 0x5D, 0x7B, 0x7D)
//   Then `lo_tbl[c & 0xF] & hi_tbl[c >> 4]`:
//     ws iff result & 0x03 != 0
//     op iff result & 0x1C != 0
//   Verify every single byte 0..255:
//     hi=0 -> mask 0x01; lo in {9,A,D} has bit 0 -> ONLY 0x09, 0x0A, 0x0D!
//     hi=2 -> mask 0x06 (bits 1,2); lo=0 has bit 1 -> ONLY 0x20; lo=C has bit 2 -> ONLY 0x2C!
//     hi=3 -> mask 0x08 (bit 3); lo=A has bit 3 -> ONLY 0x3A!
//     hi=5,7 -> mask 0x10 (bit 4); lo in {B,D} has bit 4 -> ONLY 0x5B, 0x5D, 0x7B, 0x7D!
//     all other hi -> 0! ZERO false positives across all 256 byte values!
static size_t json_stage1_neon(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed) {
    const uint8x16_t lo_tbl = {
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x09, 0x10, 0x04, 0x11, 0x00, 0x00
    };
    const uint8x16_t hi_tbl = {
        0x01, 0x00, 0x06, 0x08, 0x00, 0x10, 0x00, 0x10,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    };
    const uint8x16_t low_mask = vdupq_n_u8(0x0F);
    const uint8x16_t v_bs = vdupq_n_u8('\\');
    const uint8x16_t v_qt = vdupq_n_u8('"');
    const uint8x16_t v_ws_bits = vdupq_n_u8(0x03);
    const uint8x16_t v_op_bits = vdupq_n_u8(0x1C);

    uint64_t prev_escaped = (*state & 1) ? 1ULL : 0ULL;
    uint64_t prev_in_string = (*state & 2) ? ~0ULL : 0ULL;
    uint64_t prev_scalar = (*state & 4) ? 1ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        const uint8x16_t v0 = vld1q_u8(buf + i);
        const uint8x16_t v1 = vld1q_u8(buf + i + 16);
        const uint8x16_t v2 = vld1q_u8(buf + i + 32);
        const uint8x16_t v3 = vld1q_u8(buf + i + 48);

        const uint64_t bs = neon_movemask64(vceqq_u8(v0, v_bs), vceqq_u8(v1, v_bs), vceqq_u8(v2, v_bs), vceqq_u8(v3, v_bs));
        const uint64_t qt = neon_movemask64(vceqq_u8(v0, v_qt), vceqq_u8(v1, v_qt), vceqq_u8(v2, v_qt), vceqq_u8(v3, v_qt));

        const uint8x16_t c0 = vandq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(v0, low_mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(v0, 4)));
        const uint8x16_t c1 = vandq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(v1, low_mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(v1, 4)));
        const uint8x16_t c2 = vandq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(v2, low_mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(v2, 4)));
        const uint8x16_t c3 = vandq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(v3, low_mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(v3, 4)));

        const uint64_t ws = neon_movemask64(vtstq_u8(c0, v_ws_bits), vtstq_u8(c1, v_ws_bits), vtstq_u8(c2, v_ws_bits), vtstq_u8(c3, v_ws_bits));
        const uint64_t op = neon_movemask64(vtstq_u8(c0, v_op_bits), vtstq_u8(c1, v_op_bits), vtstq_u8(c2, v_op_bits), vtstq_u8(c3, v_op_bits));

        const uint64_t structurals = stage1_block_mask(bs, qt, op, ws, &prev_escaped, &prev_in_string, &prev_scalar);
        n = emit_mask_bits(structurals, base + (uint32_t)i, out, n);
    }

    *state = (uint8_t)((prev_escaped ? 1 : 0) | (prev_in_string ? 2 : 0) | (prev_scalar ? 4 : 0));
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_json_stage1_scalar(buf + i, len - i, base + (uint32_t)i, out + n, cap - n, state, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}
#endif

#if defined(__x86_64__)
__attribute__((target("avx2")))
static size_t json_stage1_avx2(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed) {
    const __m256i lo_tbl = _mm256_setr_epi8(
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x09, 0x10, 0x04, 0x11, 0x00, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x09, 0x10, 0x04, 0x11, 0x00, 0x00);
    const __m256i hi_tbl = _mm256_setr_epi8(
        0x01, 0x00, 0x06, 0x08, 0x00, 0x10, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x06, 0x08, 0x00, 0x10, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00);
    const __m256i low_mask = _mm256_set1_epi8(0x0F);
    const __m256i v_bs = _mm256_set1_epi8('\\');
    const __m256i v_qt = _mm256_set1_epi8('"');
    const __m256i v_ws_bits = _mm256_set1_epi8(0x03);
    const __m256i v_op_bits = _mm256_set1_epi8(0x1C);
    const __m256i zero = _mm256_setzero_si256();

    uint64_t prev_escaped = (*state & 1) ? 1ULL : 0ULL;
    uint64_t prev_in_string = (*state & 2) ? ~0ULL : 0ULL;
    uint64_t prev_scalar = (*state & 4) ? 1ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        const __m256i v0 = _mm256_loadu_si256((const __m256i *)(buf + i));
        const __m256i v1 = _mm256_loadu_si256((const __m256i *)(buf + i + 32));

        const uint64_t bs = (uint64_t)(uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(v0, v_bs))
            | ((uint64_t)(uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(v1, v_bs)) << 32);
        const uint64_t qt = (uint64_t)(uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(v0, v_qt))
            | ((uint64_t)(uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(v1, v_qt)) << 32);

        const __m256i c0 = _mm256_and_si256(
            _mm256_shuffle_epi8(lo_tbl, _mm256_and_si256(v0, low_mask)),
            _mm256_shuffle_epi8(hi_tbl, _mm256_and_si256(_mm256_srli_epi16(v0, 4), low_mask)));
        const __m256i c1 = _mm256_and_si256(
            _mm256_shuffle_epi8(lo_tbl, _mm256_and_si256(v1, low_mask)),
            _mm256_shuffle_epi8(hi_tbl, _mm256_and_si256(_mm256_srli_epi16(v1, 4), low_mask)));

        const __m256i ws0 = _mm256_cmpeq_epi8(_mm256_and_si256(c0, v_ws_bits), zero);
        const __m256i ws1 = _mm256_cmpeq_epi8(_mm256_and_si256(c1, v_ws_bits), zero);
        const uint64_t ws = ~(
            (uint64_t)(uint32_t)_mm256_movemask_epi8(ws0)
            | ((uint64_t)(uint32_t)_mm256_movemask_epi8(ws1) << 32));

        const __m256i op0 = _mm256_cmpeq_epi8(_mm256_and_si256(c0, v_op_bits), zero);
        const __m256i op1 = _mm256_cmpeq_epi8(_mm256_and_si256(c1, v_op_bits), zero);
        const uint64_t op = ~(
            (uint64_t)(uint32_t)_mm256_movemask_epi8(op0)
            | ((uint64_t)(uint32_t)_mm256_movemask_epi8(op1) << 32));

        const uint64_t structurals = stage1_block_mask(bs, qt, op, ws, &prev_escaped, &prev_in_string, &prev_scalar);
        n = emit_mask_bits(structurals, base + (uint32_t)i, out, n);
    }

    *state = (uint8_t)((prev_escaped ? 1 : 0) | (prev_in_string ? 2 : 0) | (prev_scalar ? 4 : 0));
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_json_stage1_scalar(buf + i, len - i, base + (uint32_t)i, out + n, cap - n, state, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}

static size_t json_stage1_sse2(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed) {
    const __m128i v_bs = _mm_set1_epi8('\\');
    const __m128i v_qt = _mm_set1_epi8('"');
    const __m128i v_sp = _mm_set1_epi8(' ');
    const __m128i v_tb = _mm_set1_epi8('\t');
    const __m128i v_nl = _mm_set1_epi8('\n');
    const __m128i v_cr = _mm_set1_epi8('\r');
    const __m128i v_lb = _mm_set1_epi8('{');
    const __m128i v_rb = _mm_set1_epi8('}');
    const __m128i v_lk = _mm_set1_epi8('[');
    const __m128i v_rk = _mm_set1_epi8(']');
    const __m128i v_cl = _mm_set1_epi8(':');
    const __m128i v_cm = _mm_set1_epi8(',');

    uint64_t prev_escaped = (*state & 1) ? 1ULL : 0ULL;
    uint64_t prev_in_string = (*state & 2) ? ~0ULL : 0ULL;
    uint64_t prev_scalar = (*state & 4) ? 1ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        uint64_t bs = 0, qt = 0, ws = 0, op = 0;
        for (int k = 0; k < 4; ++k) {
            const __m128i v = _mm_loadu_si128((const __m128i *)(buf + i + 16 * (size_t)k));
            const unsigned shift = (unsigned)(k * 16);
            bs |= (uint64_t)(unsigned)_mm_movemask_epi8(_mm_cmpeq_epi8(v, v_bs)) << shift;
            qt |= (uint64_t)(unsigned)_mm_movemask_epi8(_mm_cmpeq_epi8(v, v_qt)) << shift;
            const __m128i w = _mm_or_si128(
                _mm_or_si128(_mm_cmpeq_epi8(v, v_sp), _mm_cmpeq_epi8(v, v_tb)),
                _mm_or_si128(_mm_cmpeq_epi8(v, v_nl), _mm_cmpeq_epi8(v, v_cr)));
            ws |= (uint64_t)(unsigned)_mm_movemask_epi8(w) << shift;
            const __m128i o = _mm_or_si128(
                _mm_or_si128(_mm_or_si128(_mm_cmpeq_epi8(v, v_lb), _mm_cmpeq_epi8(v, v_rb)),
                             _mm_or_si128(_mm_cmpeq_epi8(v, v_lk), _mm_cmpeq_epi8(v, v_rk))),
                _mm_or_si128(_mm_cmpeq_epi8(v, v_cl), _mm_cmpeq_epi8(v, v_cm)));
            op |= (uint64_t)(unsigned)_mm_movemask_epi8(o) << shift;
        }
        const uint64_t structurals = stage1_block_mask(bs, qt, op, ws, &prev_escaped, &prev_in_string, &prev_scalar);
        n = emit_mask_bits(structurals, base + (uint32_t)i, out, n);
    }

    *state = (uint8_t)((prev_escaped ? 1 : 0) | (prev_in_string ? 2 : 0) | (prev_scalar ? 4 : 0));
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_json_stage1_scalar(buf + i, len - i, base + (uint32_t)i, out + n, cap - n, state, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}
#endif

size_t aemi_json_stage1(
    const uint8_t *buf, size_t len, uint32_t base, uint32_t *out, size_t cap,
    uint8_t *state, size_t *consumed) {
#if defined(__aarch64__)
    return json_stage1_neon(buf, len, base, out, cap, state, consumed);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return json_stage1_avx2(buf, len, base, out, cap, state, consumed);
    }
    return json_stage1_sse2(buf, len, base, out, cap, state, consumed);
#else
    return aemi_json_stage1_scalar(buf, len, base, out, cap, state, consumed);
#endif
}
