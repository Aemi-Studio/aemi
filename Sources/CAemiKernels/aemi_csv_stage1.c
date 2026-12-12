//
//  aemi_csv_stage1.c
//  CAemiKernels
//
//  64-byte SIMD Stage-1 structural indexer for RFC 4180 CSV (Chang & Lemire, simdcsv):
//  scans `buf[0 ..< len]` 64 bytes at a time (NEON on arm64, AVX2/SSE2 on x86-64, scalar oracle)
//  and writes the byte offsets of every unquoted delimiter, unquoted CR/LF, and quote character
//  (or optionally only unquoted delimiters & line breaks) into `out[0 ..< cap]`, while maintaining
//  exact cross-block `in_quote` state via 64-bit prefix-XOR (`""` doubled quotes self-cancel!).
//
//  Mode flags (`flags`):
//    - 0 (`AEMI_CSV_ALL_STRUCTURAL`): emit positions of ALL quotes, delimiters, CR, LF (matching
//      `SIMDScanner.scanStructural`, with bit-packed SIMD extraction instead of a 64-iter Swift loop).
//    - 1 (`AEMI_CSV_UNQUOTED_ONLY`): emit ONLY delimiters, CR, and LF that lie OUTSIDE quoted fields
//      (using 64-bit prefix-XOR over `"` positions; updates `*in_quote` across chunks).
//
//  Libc-free / Embedded-Swift clean. No read past `buf + len`, no write past `out + cap`.
//

#include "CAemiKernels.h"

#include <CAemiCPU.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

static inline uint64_t csv_prefix_xor64(uint64_t x) {
#if defined(__aarch64__) && defined(__ARM_FEATURE_AES)
    return (uint64_t)vmull_p64((poly64_t)x, (poly64_t)~0ULL);
#else
    x ^= x << 1;
    x ^= x << 2;
    x ^= x << 4;
    x ^= x << 8;
    x ^= x << 16;
    x ^= x << 32;
    return x;
#endif
}

static inline size_t csv_emit_bits(uint64_t mask, uint32_t block_base, uint32_t *out, size_t n) {
    while (mask != 0) {
        out[n++] = block_base + (uint32_t)__builtin_ctzll(mask);
        mask &= mask - 1;
    }
    return n;
}

size_t aemi_csv_stage1_scalar(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed) {
    int inside = (*in_quote != 0);
    const int unquoted_only = (flags & AEMI_CSV_UNQUOTED_ONLY) != 0;
    size_t n = 0, i = 0;
    for (; i < len; ++i) {
        const uint8_t c = buf[i];
        if (c == quote) {
            inside = !inside;
            if (!unquoted_only) {
                if (n == cap) {
                    inside = !inside;  // rewind quote flip since byte `i` was not consumed
                    break;
                }
                out[n++] = base + (uint32_t)i;
            }
        } else if (c == delimiter || c == 0x0Au || c == 0x0Du) {
            if (!unquoted_only || !inside) {
                if (n == cap) {
                    break;
                }
                out[n++] = base + (uint32_t)i;
            }
        }
    }
    *in_quote = (uint8_t)(inside ? 1 : 0);
    *consumed = i;
    return n;
}

#if defined(__aarch64__)
static inline uint64_t csv_neon_movemask64(uint8x16_t m0, uint8x16_t m1, uint8x16_t m2, uint8x16_t m3) {
    const uint8x16_t bit_mask = {0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
                                 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80};
    const uint8x16_t s0 = vpaddq_u8(vandq_u8(m0, bit_mask), vandq_u8(m1, bit_mask));
    const uint8x16_t s1 = vpaddq_u8(vandq_u8(m2, bit_mask), vandq_u8(m3, bit_mask));
    const uint8x16_t s2 = vpaddq_u8(s0, s1);
    const uint8x16_t s3 = vpaddq_u8(s2, s2);
    return vgetq_lane_u64(vreinterpretq_u64_u8(s3), 0);
}

static size_t aemi_csv_stage1_neon(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed) {
    const uint8x16_t v_q = vdupq_n_u8(quote);
    const uint8x16_t v_d = vdupq_n_u8(delimiter);
    const uint8x16_t v_cr = vdupq_n_u8(0x0Du);
    const uint8x16_t v_lf = vdupq_n_u8(0x0Au);
    const int unquoted_only = (flags & AEMI_CSV_UNQUOTED_ONLY) != 0;
    uint64_t prev_in_q = (*in_quote != 0) ? ~0ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        const uint8x16_t b0 = vld1q_u8(buf + i);
        const uint8x16_t b1 = vld1q_u8(buf + i + 16);
        const uint8x16_t b2 = vld1q_u8(buf + i + 32);
        const uint8x16_t b3 = vld1q_u8(buf + i + 48);

        const uint8x16_t q0 = vceqq_u8(b0, v_q), q1 = vceqq_u8(b1, v_q);
        const uint8x16_t q2 = vceqq_u8(b2, v_q), q3 = vceqq_u8(b3, v_q);
        const uint8x16_t s0 = vorrq_u8(vorrq_u8(vceqq_u8(b0, v_d), vceqq_u8(b0, v_cr)), vceqq_u8(b0, v_lf));
        const uint8x16_t s1 = vorrq_u8(vorrq_u8(vceqq_u8(b1, v_d), vceqq_u8(b1, v_cr)), vceqq_u8(b1, v_lf));
        const uint8x16_t s2 = vorrq_u8(vorrq_u8(vceqq_u8(b2, v_d), vceqq_u8(b2, v_cr)), vceqq_u8(b2, v_lf));
        const uint8x16_t s3 = vorrq_u8(vorrq_u8(vceqq_u8(b3, v_d), vceqq_u8(b3, v_cr)), vceqq_u8(b3, v_lf));

        if (!unquoted_only) {
            // Fast-skip 64B blocks with zero structural bytes in 1 horizontal max
            const uint8x16_t any = vorrq_u8(vorrq_u8(vorrq_u8(q0, s0), vorrq_u8(q1, s1)),
                                            vorrq_u8(vorrq_u8(q2, s2), vorrq_u8(q3, s3)));
            if (vmaxvq_u8(any) == 0) {
                continue;
            }
            const uint64_t qmask = csv_neon_movemask64(q0, q1, q2, q3);
            const uint64_t smask = csv_neon_movemask64(s0, s1, s2, s3);
            prev_in_q = (uint64_t)((int64_t)(csv_prefix_xor64(qmask) ^ prev_in_q) >> 63);
            n = csv_emit_bits(qmask | smask, base + (uint32_t)i, out, n);
        } else {
            const uint64_t qmask = csv_neon_movemask64(q0, q1, q2, q3);
            const uint64_t smask = csv_neon_movemask64(s0, s1, s2, s3);
            const uint64_t str_mask = csv_prefix_xor64(qmask) ^ prev_in_q;
            prev_in_q = (uint64_t)((int64_t)str_mask >> 63);
            // A separator is outside quotes iff !(str_mask | qmask)
            const uint64_t emit = smask & ~(str_mask | qmask);
            n = csv_emit_bits(emit, base + (uint32_t)i, out, n);
        }
    }

    *in_quote = (uint8_t)(prev_in_q ? 1 : 0);
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_csv_stage1_scalar(
            buf + i, len - i, delimiter, quote, flags, base + (uint32_t)i, out + n, cap - n, in_quote, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}
#endif

#if defined(__x86_64__)
static size_t aemi_csv_stage1_sse2(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed) {
    const __m128i v_q = _mm_set1_epi8((char)quote);
    const __m128i v_d = _mm_set1_epi8((char)delimiter);
    const __m128i v_cr = _mm_set1_epi8(0x0D);
    const __m128i v_lf = _mm_set1_epi8(0x0A);
    const int unquoted_only = (flags & AEMI_CSV_UNQUOTED_ONLY) != 0;
    uint64_t prev_in_q = (*in_quote != 0) ? ~0ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        uint64_t qmask = 0, smask = 0;
        for (int k = 0; k < 4; ++k) {
            const __m128i b = _mm_loadu_si128((const __m128i *)(const void *)(buf + i + (size_t)k * 16));
            const __m128i q = _mm_cmpeq_epi8(b, v_q);
            const __m128i s = _mm_or_si128(_mm_or_si128(_mm_cmpeq_epi8(b, v_d), _mm_cmpeq_epi8(b, v_cr)), _mm_cmpeq_epi8(b, v_lf));
            qmask |= (uint64_t)(uint32_t)_mm_movemask_epi8(q) << (k * 16);
            smask |= (uint64_t)(uint32_t)_mm_movemask_epi8(s) << (k * 16);
        }
        const uint64_t str_mask = csv_prefix_xor64(qmask) ^ prev_in_q;
        prev_in_q = (uint64_t)((int64_t)str_mask >> 63);
        const uint64_t emit = unquoted_only ? (smask & ~(str_mask | qmask)) : (qmask | smask);
        n = csv_emit_bits(emit, base + (uint32_t)i, out, n);
    }

    *in_quote = (uint8_t)(prev_in_q ? 1 : 0);
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_csv_stage1_scalar(
            buf + i, len - i, delimiter, quote, flags, base + (uint32_t)i, out + n, cap - n, in_quote, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}

__attribute__((target("avx2")))
static size_t aemi_csv_stage1_avx2(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed) {
    const __m256i v_q = _mm256_set1_epi8((char)quote);
    const __m256i v_d = _mm256_set1_epi8((char)delimiter);
    const __m256i v_cr = _mm256_set1_epi8(0x0D);
    const __m256i v_lf = _mm256_set1_epi8(0x0A);
    const int unquoted_only = (flags & AEMI_CSV_UNQUOTED_ONLY) != 0;
    uint64_t prev_in_q = (*in_quote != 0) ? ~0ULL : 0ULL;

    size_t n = 0, i = 0;
    for (; i + 64 <= len && cap - n >= 64; i += 64) {
        const __m256i b0 = _mm256_loadu_si256((const __m256i *)(const void *)(buf + i));
        const __m256i b1 = _mm256_loadu_si256((const __m256i *)(const void *)(buf + i + 32));
        const __m256i q0 = _mm256_cmpeq_epi8(b0, v_q), q1 = _mm256_cmpeq_epi8(b1, v_q);
        const __m256i s0 = _mm256_or_si256(_mm256_or_si256(_mm256_cmpeq_epi8(b0, v_d), _mm256_cmpeq_epi8(b0, v_cr)),
                                           _mm256_cmpeq_epi8(b0, v_lf));
        const __m256i s1 = _mm256_or_si256(_mm256_or_si256(_mm256_cmpeq_epi8(b1, v_d), _mm256_cmpeq_epi8(b1, v_cr)),
                                           _mm256_cmpeq_epi8(b1, v_lf));
        const uint64_t qmask = (uint64_t)(uint32_t)_mm256_movemask_epi8(q0) | ((uint64_t)(uint32_t)_mm256_movemask_epi8(q1) << 32);
        const uint64_t smask = (uint64_t)(uint32_t)_mm256_movemask_epi8(s0) | ((uint64_t)(uint32_t)_mm256_movemask_epi8(s1) << 32);
        const uint64_t str_mask = csv_prefix_xor64(qmask) ^ prev_in_q;
        prev_in_q = (uint64_t)((int64_t)str_mask >> 63);
        const uint64_t emit = unquoted_only ? (smask & ~(str_mask | qmask)) : (qmask | smask);
        n = csv_emit_bits(emit, base + (uint32_t)i, out, n);
    }

    *in_quote = (uint8_t)(prev_in_q ? 1 : 0);
    if (i < len && n < cap) {
        size_t tail_consumed = 0;
        n += aemi_csv_stage1_scalar(
            buf + i, len - i, delimiter, quote, flags, base + (uint32_t)i, out + n, cap - n, in_quote, &tail_consumed);
        i += tail_consumed;
    }
    *consumed = i;
    return n;
}
#endif

size_t aemi_csv_stage1(
    const uint8_t *buf, size_t len, uint8_t delimiter, uint8_t quote, uint32_t flags,
    uint32_t base, uint32_t *out, size_t cap, uint8_t *in_quote, size_t *consumed) {
    if (buf == NULL || len == 0 || out == NULL || cap == 0) {
        if (consumed != NULL) {
            *consumed = 0;
        }
        return 0;
    }
#if defined(__aarch64__)
    if (len >= 64 && cap >= 64) {
        return aemi_csv_stage1_neon(buf, len, delimiter, quote, flags, base, out, cap, in_quote, consumed);
    }
#elif defined(__x86_64__)
    if (len >= 64 && cap >= 64) {
        if (aemi_cpu_has(AEMI_CPU_AVX2)) {
            return aemi_csv_stage1_avx2(buf, len, delimiter, quote, flags, base, out, cap, in_quote, consumed);
        }
        return aemi_csv_stage1_sse2(buf, len, delimiter, quote, flags, base, out, cap, in_quote, consumed);
    }
#endif
    return aemi_csv_stage1_scalar(buf, len, delimiter, quote, flags, base, out, cap, in_quote, consumed);
}
