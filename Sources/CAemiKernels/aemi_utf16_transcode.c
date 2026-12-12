//
//  aemi_utf16.c
//  CAemiKernels
//
//  SIMD UTF-16LE -> UTF-8 transcoding inspired by Muła & Lemire (SPE 2022, `simdutf`):
//  - Fast 8-unit NEON / SSE2 ASCII narrow path (`vqmovn_u16` / `_mm_packus_epi16`, 8 bytes/iter).
//  - Fast 8-unit NEON 2-byte BMP (`< 0x800`) path when no surrogate or 3-byte code unit is present.
//  - Exact RFC 3629 / Unicode §3.9 surrogate-pair validation & encoding (rejects lone surrogates).
//  Freestanding C11 (zero external libc dependencies; Embedded Swift compatible).
//

#include "CAemiKernels.h"

#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#define AEMI_UTF16_NEON 1
#elif defined(__SSE2__) || defined(_M_X64) || defined(__x86_64__)
#include <emmintrin.h>
#define AEMI_UTF16_SSE2 1
#endif

static inline uint16_t read_le16(const uint8_t *p) {
    return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

int64_t aemi_utf16le_to_utf8_scalar(
    const uint8_t *src,
    size_t unit_count,
    uint8_t *dst,
    size_t dst_cap
) {
    if (unit_count == 0) return 0;
    if (src == NULL || dst == NULL) return -1;

    size_t i = 0;
    size_t out = 0;
    while (i < unit_count) {
        uint32_t u = read_le16(src + i * 2);
        if (u < 0x80u) {
            if (out + 1 > dst_cap) return -2;
            dst[out++] = (uint8_t)u;
            i += 1;
        } else if (u < 0x800u) {
            if (out + 2 > dst_cap) return -2;
            dst[out++] = (uint8_t)(0xC0u | (u >> 6));
            dst[out++] = (uint8_t)(0x80u | (u & 0x3Fu));
            i += 1;
        } else if (u >= 0xD800u && u <= 0xDBFFu) {
            // High surrogate: must be followed by a low surrogate in [0xDC00, 0xDFFF].
            if (i + 1 >= unit_count) return -1;
            uint32_t low = read_le16(src + (i + 1) * 2);
            if (low < 0xDC00u || low > 0xDFFFu) return -1;
            uint32_t cp = 0x10000u + (((u - 0xD800u) << 10) | (low - 0xDC00u));
            if (out + 4 > dst_cap) return -2;
            dst[out++] = (uint8_t)(0xF0u | (cp >> 18));
            dst[out++] = (uint8_t)(0x80u | ((cp >> 12) & 0x3Fu));
            dst[out++] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
            dst[out++] = (uint8_t)(0x80u | (cp & 0x3Fu));
            i += 2;
        } else if (u >= 0xDC00u && u <= 0xDFFFu) {
            // Lone low surrogate.
            return -1;
        } else {
            if (out + 3 > dst_cap) return -2;
            dst[out++] = (uint8_t)(0xE0u | (u >> 12));
            dst[out++] = (uint8_t)(0x80u | ((u >> 6) & 0x3Fu));
            dst[out++] = (uint8_t)(0x80u | (u & 0x3Fu));
            i += 1;
        }
    }
    return (int64_t)out;
}

int64_t aemi_utf16le_to_utf8(
    const uint8_t *src,
    size_t unit_count,
    uint8_t *dst,
    size_t dst_cap
) {
    if (unit_count == 0) return 0;
    if (src == NULL || dst == NULL) return -1;

    size_t i = 0;
    size_t out = 0;

#if defined(AEMI_UTF16_NEON)
    const uint16x8_t v_high_ascii = vdupq_n_u16(0xFF80u);
    const uint16x8_t v_high_2byte = vdupq_n_u16(0xF800u);
    const uint16x8_t v_0x80 = vdupq_n_u16(0x0080u);
    const uint16x8_t v_0x3F = vdupq_n_u16(0x003Fu);
    const uint16x8_t v_0xC0 = vdupq_n_u16(0x00C0u);

    while (i + 8 <= unit_count) {
        uint16x8_t v = vreinterpretq_u16_u8(vld1q_u8(src + i * 2));
        // Fast path 1: all 8 UTF-16 code units are ASCII (< 0x80).
        if (vmaxvq_u16(vandq_u16(v, v_high_ascii)) == 0) {
            if (out + 8 > dst_cap) return -2;
            vst1_u8(dst + out, vmovn_u16(v));
            out += 8;
            i += 8;
            continue;
        }
        // Fast path 2: all 8 code units are strictly 2-byte UTF-8 (in [0x80, 0x7FF]) — common in
        // Cyrillic, Greek, Arabic, Hebrew, and accented European text.
        if (vmaxvq_u16(vandq_u16(v, v_high_2byte)) == 0 && vminvq_u16(v) >= 0x0080u) {
            if (out + 16 > dst_cap) return -2;
            uint8x8_t b0 = vmovn_u16(vorrq_u16(v_0xC0, vshrq_n_u16(v, 6)));
            uint8x8_t b1 = vmovn_u16(vorrq_u16(v_0x80, vandq_u16(v, v_0x3F)));
            uint8x8x2_t paired = { { b0, b1 } };
            vst2_u8(dst + out, paired);
            out += 16;
            i += 8;
            continue;
        }
        // Mixed block (ASCII + BMP + surrogates): step scalar through this 8-unit window so the
        // next aligned/unaligned window immediately re-enters NEON fast paths.
        size_t window_end = i + 8;
        while (i < window_end) {
            uint32_t u = read_le16(src + i * 2);
            if (u < 0x80u) {
                if (out + 1 > dst_cap) return -2;
                dst[out++] = (uint8_t)u;
                i += 1;
            } else if (u < 0x800u) {
                if (out + 2 > dst_cap) return -2;
                dst[out++] = (uint8_t)(0xC0u | (u >> 6));
                dst[out++] = (uint8_t)(0x80u | (u & 0x3Fu));
                i += 1;
            } else if (u >= 0xD800u && u <= 0xDBFFu) {
                if (i + 1 >= unit_count) return -1;
                uint32_t low = read_le16(src + (i + 1) * 2);
                if (low < 0xDC00u || low > 0xDFFFu) return -1;
                uint32_t cp = 0x10000u + (((u - 0xD800u) << 10) | (low - 0xDC00u));
                if (out + 4 > dst_cap) return -2;
                dst[out++] = (uint8_t)(0xF0u | (cp >> 18));
                dst[out++] = (uint8_t)(0x80u | ((cp >> 12) & 0x3Fu));
                dst[out++] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
                dst[out++] = (uint8_t)(0x80u | (cp & 0x3Fu));
                i += 2;
            } else if (u >= 0xDC00u && u <= 0xDFFFu) {
                return -1;
            } else {
                if (out + 3 > dst_cap) return -2;
                dst[out++] = (uint8_t)(0xE0u | (u >> 12));
                dst[out++] = (uint8_t)(0x80u | ((u >> 6) & 0x3Fu));
                dst[out++] = (uint8_t)(0x80u | (u & 0x3Fu));
                i += 1;
            }
        }
    }
#elif defined(AEMI_UTF16_SSE2)
    const __m128i v_high_ascii = _mm_set1_epi16((short)0xFF80);
    while (i + 8 <= unit_count) {
        __m128i v = _mm_loadu_si128((const __m128i *)(src + i * 2));
        if (_mm_movemask_epi8(_mm_cmpeq_epi16(_mm_and_si128(v, v_high_ascii), _mm_setzero_si128())) == 0xFFFF) {
            if (out + 8 > dst_cap) return -2;
            __m128i packed = _mm_packus_epi16(v, v);
            _mm_storel_epi64((__m128i *)(dst + out), packed);
            out += 8;
            i += 8;
            continue;
        }
        break;
    }
#endif

    if (i < unit_count) {
        int64_t tail = aemi_utf16le_to_utf8_scalar(src + i * 2, unit_count - i, dst + out, dst_cap - out);
        if (tail < 0) return tail;
        out += (size_t)tail;
    }
    return (int64_t)out;
}
