//
//  aemi_html_escape.c
//  CAemiKernels
//
//  Single-pass SIMD HTML5 text (`&`, `<`, `>`) and attribute (`&`, `<`, `>`, `"`, `'`) escaping.
//  Unlike `aemi_copy_until_control_or_any`, these kernels intentionally ignore ASCII control bytes
//  (`\n`, `\t`, `\r`), eliminating false stops on every newline in multiline HTML/Markdown/code
//  blocks, and emit entity replacements inline in C so callers copy bytes once instead of twice.
//

#include "CAemiKernels.h"

#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

// MARK: - Shared entity emission helpers

static inline size_t emit_text_entity(uint8_t *dst, size_t dst_cap, size_t out_pos, uint8_t b, int *fit) {
    const char *rep = NULL;
    size_t rlen = 0;
    switch (b) {
        case '&':
            rep = "&amp;";
            rlen = 5;
            break;
        case '<':
            rep = "&lt;";
            rlen = 4;
            break;
        case '>':
            rep = "&gt;";
            rlen = 4;
            break;
        default:
            if (out_pos >= dst_cap) {
                *fit = 0;
                return out_pos;
            }
            dst[out_pos] = b;
            *fit = 1;
            return out_pos + 1;
    }
    if (out_pos + rlen > dst_cap) {
        *fit = 0;
        return out_pos;
    }
    memcpy(dst + out_pos, rep, rlen);
    *fit = 1;
    return out_pos + rlen;
}

static inline size_t emit_attr_entity(uint8_t *dst, size_t dst_cap, size_t out_pos, uint8_t b, int *fit) {
    const char *rep = NULL;
    size_t rlen = 0;
    switch (b) {
        case '&':
            rep = "&amp;";
            rlen = 5;
            break;
        case '<':
            rep = "&lt;";
            rlen = 4;
            break;
        case '>':
            rep = "&gt;";
            rlen = 4;
            break;
        case '"':
            rep = "&quot;";
            rlen = 6;
            break;
        case '\'':
            rep = "&#39;";
            rlen = 5;
            break;
        default:
            if (out_pos >= dst_cap) {
                *fit = 0;
                return out_pos;
            }
            dst[out_pos] = b;
            *fit = 1;
            return out_pos + 1;
    }
    if (out_pos + rlen > dst_cap) {
        *fit = 0;
        return out_pos;
    }
    memcpy(dst + out_pos, rep, rlen);
    *fit = 1;
    return out_pos + rlen;
}

// MARK: - Scalar references (differential-test oracles)

size_t aemi_escape_html_text_scalar(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    size_t in_pos = 0;
    size_t out_pos = 0;
    while (in_pos < src_len) {
        int fit = 0;
        size_t next_out = emit_text_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) break;
        out_pos = next_out;
        in_pos += 1;
    }
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

size_t aemi_escape_html_attr_scalar(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    size_t in_pos = 0;
    size_t out_pos = 0;
    while (in_pos < src_len) {
        int fit = 0;
        size_t next_out = emit_attr_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) break;
        out_pos = next_out;
        in_pos += 1;
    }
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

// MARK: - ARM64 NEON implementations

#if defined(__aarch64__)
static inline uint64_t neon_mask_bits(uint8x16_t mask) {
    return vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(mask), 4)), 0);
}

static size_t escape_text_neon_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const uint8x16_t v_amp = vdupq_n_u8('&');
    const uint8x16_t v_lt = vdupq_n_u8('<');
    const uint8x16_t v_gt = vdupq_n_u8('>');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 64 <= src_len && out_pos + 64 <= dst_cap) {
        const uint8x16_t v0 = vld1q_u8(src + in_pos);
        const uint8x16_t v1 = vld1q_u8(src + in_pos + 16);
        const uint8x16_t v2 = vld1q_u8(src + in_pos + 32);
        const uint8x16_t v3 = vld1q_u8(src + in_pos + 48);
        const uint8x16_t m0 = vorrq_u8(vorrq_u8(vceqq_u8(v0, v_amp), vceqq_u8(v0, v_lt)), vceqq_u8(v0, v_gt));
        const uint8x16_t m1 = vorrq_u8(vorrq_u8(vceqq_u8(v1, v_amp), vceqq_u8(v1, v_lt)), vceqq_u8(v1, v_gt));
        const uint8x16_t m2 = vorrq_u8(vorrq_u8(vceqq_u8(v2, v_amp), vceqq_u8(v2, v_lt)), vceqq_u8(v2, v_gt));
        const uint8x16_t m3 = vorrq_u8(vorrq_u8(vceqq_u8(v3, v_amp), vceqq_u8(v3, v_lt)), vceqq_u8(v3, v_gt));
        if (vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) == 0) {
            vst1q_u8(dst + out_pos, v0);
            vst1q_u8(dst + out_pos + 16, v1);
            vst1q_u8(dst + out_pos + 32, v2);
            vst1q_u8(dst + out_pos + 48, v3);
            in_pos += 64;
            out_pos += 64;
            continue;
        }
        break;
    }

    while (in_pos + 16 <= src_len && out_pos + 16 <= dst_cap) {
        const uint8x16_t v = vld1q_u8(src + in_pos);
        const uint8x16_t m = vorrq_u8(vorrq_u8(vceqq_u8(v, v_amp), vceqq_u8(v, v_lt)), vceqq_u8(v, v_gt));
        const uint64_t bits = neon_mask_bits(m);
        if (bits == 0) {
            vst1q_u8(dst + out_pos, v);
            in_pos += 16;
            out_pos += 16;
            continue;
        }
        const size_t clean = (size_t)(__builtin_ctzll(bits) >> 2);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_text_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = aemi_escape_html_text_scalar(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

static size_t escape_attr_neon_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const uint8x16_t v_amp = vdupq_n_u8('&');
    const uint8x16_t v_lt = vdupq_n_u8('<');
    const uint8x16_t v_gt = vdupq_n_u8('>');
    const uint8x16_t v_dq = vdupq_n_u8('"');
    const uint8x16_t v_sq = vdupq_n_u8('\'');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 16 <= src_len && out_pos + 16 <= dst_cap) {
        const uint8x16_t v = vld1q_u8(src + in_pos);
        const uint8x16_t m0 = vorrq_u8(vceqq_u8(v, v_amp), vceqq_u8(v, v_lt));
        const uint8x16_t m1 = vorrq_u8(vceqq_u8(v, v_gt), vceqq_u8(v, v_dq));
        const uint8x16_t m = vorrq_u8(vorrq_u8(m0, m1), vceqq_u8(v, v_sq));
        const uint64_t bits = neon_mask_bits(m);
        if (bits == 0) {
            vst1q_u8(dst + out_pos, v);
            in_pos += 16;
            out_pos += 16;
            continue;
        }
        const size_t clean = (size_t)(__builtin_ctzll(bits) >> 2);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_attr_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = aemi_escape_html_attr_scalar(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}
#endif

// MARK: - x86-64 SSE2 & AVX2 implementations

#if defined(__x86_64__)
static size_t escape_text_sse2_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const __m128i v_amp = _mm_set1_epi8('&');
    const __m128i v_lt = _mm_set1_epi8('<');
    const __m128i v_gt = _mm_set1_epi8('>');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 16 <= src_len && out_pos + 16 <= dst_cap) {
        const __m128i v = _mm_loadu_si128((const __m128i *)(src + in_pos));
        const __m128i m = _mm_or_si128(
            _mm_or_si128(_mm_cmpeq_epi8(v, v_amp), _mm_cmpeq_epi8(v, v_lt)),
            _mm_cmpeq_epi8(v, v_gt));
        const unsigned mask = (unsigned)_mm_movemask_epi8(m);
        if (mask == 0) {
            _mm_storeu_si128((__m128i *)(dst + out_pos), v);
            in_pos += 16;
            out_pos += 16;
            continue;
        }
        const size_t clean = (size_t)__builtin_ctz(mask);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_text_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = aemi_escape_html_text_scalar(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

__attribute__((target("avx2")))
static size_t escape_text_avx2_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const __m256i v_amp = _mm256_set1_epi8('&');
    const __m256i v_lt = _mm256_set1_epi8('<');
    const __m256i v_gt = _mm256_set1_epi8('>');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 32 <= src_len && out_pos + 32 <= dst_cap) {
        const __m256i v = _mm256_loadu_si256((const __m256i *)(src + in_pos));
        const __m256i m = _mm256_or_si256(
            _mm256_or_si256(_mm256_cmpeq_epi8(v, v_amp), _mm256_cmpeq_epi8(v, v_lt)),
            _mm256_cmpeq_epi8(v, v_gt));
        const unsigned mask = (unsigned)_mm256_movemask_epi8(m);
        if (mask == 0) {
            _mm256_storeu_si256((__m256i *)(dst + out_pos), v);
            in_pos += 32;
            out_pos += 32;
            continue;
        }
        const size_t clean = (size_t)__builtin_ctz(mask);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_text_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = escape_text_sse2_impl(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

static size_t escape_attr_sse2_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const __m128i v_amp = _mm_set1_epi8('&');
    const __m128i v_lt = _mm_set1_epi8('<');
    const __m128i v_gt = _mm_set1_epi8('>');
    const __m128i v_dq = _mm_set1_epi8('"');
    const __m128i v_sq = _mm_set1_epi8('\'');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 16 <= src_len && out_pos + 16 <= dst_cap) {
        const __m128i v = _mm_loadu_si128((const __m128i *)(src + in_pos));
        const __m128i m0 = _mm_or_si128(_mm_cmpeq_epi8(v, v_amp), _mm_cmpeq_epi8(v, v_lt));
        const __m128i m1 = _mm_or_si128(_mm_cmpeq_epi8(v, v_gt), _mm_cmpeq_epi8(v, v_dq));
        const __m128i m = _mm_or_si128(_mm_or_si128(m0, m1), _mm_cmpeq_epi8(v, v_sq));
        const unsigned mask = (unsigned)_mm_movemask_epi8(m);
        if (mask == 0) {
            _mm_storeu_si128((__m128i *)(dst + out_pos), v);
            in_pos += 16;
            out_pos += 16;
            continue;
        }
        const size_t clean = (size_t)__builtin_ctz(mask);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_attr_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = aemi_escape_html_attr_scalar(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}

__attribute__((target("avx2")))
static size_t escape_attr_avx2_impl(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
    const __m256i v_amp = _mm256_set1_epi8('&');
    const __m256i v_lt = _mm256_set1_epi8('<');
    const __m256i v_gt = _mm256_set1_epi8('>');
    const __m256i v_dq = _mm256_set1_epi8('"');
    const __m256i v_sq = _mm256_set1_epi8('\'');
    size_t in_pos = 0;
    size_t out_pos = 0;

    while (in_pos + 32 <= src_len && out_pos + 32 <= dst_cap) {
        const __m256i v = _mm256_loadu_si256((const __m256i *)(src + in_pos));
        const __m256i m0 = _mm256_or_si256(_mm256_cmpeq_epi8(v, v_amp), _mm256_cmpeq_epi8(v, v_lt));
        const __m256i m1 = _mm256_or_si256(_mm256_cmpeq_epi8(v, v_gt), _mm256_cmpeq_epi8(v, v_dq));
        const __m256i m = _mm256_or_si256(_mm256_or_si256(m0, m1), _mm256_cmpeq_epi8(v, v_sq));
        const unsigned mask = (unsigned)_mm256_movemask_epi8(m);
        if (mask == 0) {
            _mm256_storeu_si256((__m256i *)(dst + out_pos), v);
            in_pos += 32;
            out_pos += 32;
            continue;
        }
        const size_t clean = (size_t)__builtin_ctz(mask);
        if (clean > 0) {
            memcpy(dst + out_pos, src + in_pos, clean);
            in_pos += clean;
            out_pos += clean;
        }
        int fit = 0;
        const size_t next_out = emit_attr_entity(dst, dst_cap, out_pos, src[in_pos], &fit);
        if (!fit) {
            if (consumed != NULL) *consumed = in_pos;
            return out_pos;
        }
        out_pos = next_out;
        in_pos += 1;
    }

    size_t tail_consumed = 0;
    const size_t tail_written = escape_attr_sse2_impl(
        dst + out_pos, dst_cap - out_pos, src + in_pos, src_len - in_pos, &tail_consumed);
    in_pos += tail_consumed;
    out_pos += tail_written;
    if (consumed != NULL) *consumed = in_pos;
    return out_pos;
}
#endif

// MARK: - Self-guarding named backends & runtime dispatch

size_t aemi_escape_html_text_neon(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__aarch64__)
    return escape_text_neon_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_text_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_text_sse2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__x86_64__)
    return escape_text_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_text_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_text_avx2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return escape_text_avx2_impl(dst, dst_cap, src, src_len, consumed);
    }
    return escape_text_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_text_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_text(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__aarch64__)
    return escape_text_neon_impl(dst, dst_cap, src, src_len, consumed);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return escape_text_avx2_impl(dst, dst_cap, src, src_len, consumed);
    }
    return escape_text_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_text_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_attr_neon(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__aarch64__)
    return escape_attr_neon_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_attr_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_attr_sse2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__x86_64__)
    return escape_attr_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_attr_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_attr_avx2(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return escape_attr_avx2_impl(dst, dst_cap, src, src_len, consumed);
    }
    return escape_attr_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_attr_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}

size_t aemi_escape_html_attr(
    uint8_t *dst, size_t dst_cap, const uint8_t *src, size_t src_len, size_t *consumed) {
#if defined(__aarch64__)
    return escape_attr_neon_impl(dst, dst_cap, src, src_len, consumed);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return escape_attr_avx2_impl(dst, dst_cap, src, src_len, consumed);
    }
    return escape_attr_sse2_impl(dst, dst_cap, src, src_len, consumed);
#else
    return aemi_escape_html_attr_scalar(dst, dst_cap, src, src_len, consumed);
#endif
}
