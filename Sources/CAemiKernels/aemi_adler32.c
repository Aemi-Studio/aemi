//
//  aemi_adler32.c
//  CAemiKernels
//
//  RFC 1950 §2.2 Adler-32 checksum (`s2 * 65536 + s1` mod 65521) — SIMD vectorized across
//  arm64 NEON (`vpadalq_u8` + `vmlal_u8` weighted ramp), x86-64 AVX2 (`vpsadbw` + `vpmaddubsw`),
//  x86-64 SSSE3, and an exact scalar reference oracle. Libc-free / Embedded-Swift clean.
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

#define ADLER_BASE 65521u
// Largest run before 32-bit s2 accumulator can overflow (zlib's NMAX = 5552; rounded down to multiple of 64 = 5504 for SIMD).
#define ADLER_NMAX 5552u
#define ADLER_NMAX_SIMD 5504u

uint32_t aemi_adler32_update_scalar(uint32_t adler, const uint8_t *buf, size_t len) {
    uint32_t s1 = adler & 0xFFFFu;
    uint32_t s2 = (adler >> 16) & 0xFFFFu;
    if (buf == NULL || len == 0) {
        return (s2 << 16) | s1;
    }
    while (len > 0) {
        size_t chunk = len < ADLER_NMAX ? len : ADLER_NMAX;
        len -= chunk;
        for (size_t i = 0; i < chunk; ++i) {
            s1 += buf[i];
            s2 += s1;
        }
        buf += chunk;
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
    }
    return (s2 << 16) | s1;
}

#if defined(__aarch64__)
static uint32_t aemi_adler32_neon(uint32_t adler, const uint8_t *buf, size_t len) {
    uint32_t s1 = adler & 0xFFFFu;
    uint32_t s2 = (adler >> 16) & 0xFFFFu;

    const uint8x8_t w_lo = {16, 15, 14, 13, 12, 11, 10, 9};
    const uint8x8_t w_hi = {8, 7, 6, 5, 4, 3, 2, 1};

    // Process up to ADLER_NMAX_SIMD (5504 = 344 * 16) bytes per modulo reduction.
    // Within 16-byte steps:
    //   After k blocks of 16 bytes:
    //     s2 += 16 * s1_prev + sum_{j=0..15} (16 - j) * b[j]
    //     s1 += sum_{j=0..15} b[j]
    // Using u32 accumulators for vs1 (sum of bytes) and vs2_prev (running sum of s1_before_block)
    // and u16/u32 weighted sums:
    //   Max byte sum in 344*16 = 5504 bytes is 5504*255 = 1,403,520 (fits easily in u32).
    //   Max weighted sum in 16 bytes is 255 * 136 = 34,680; summed in u32 across 344 blocks is 11.9M (fits easily in u32).
    while (len >= 16) {
        size_t blocks = len / 16;
        if (blocks > ADLER_NMAX_SIMD / 16) {
            blocks = ADLER_NMAX_SIMD / 16;
        }
        size_t chunk = blocks * 16;

        uint32x4_t v_ps = vdupq_n_u32(0);   // accumulated previous byte-sums (multiplied by 16 at end)
        uint32x4_t v_s1 = vdupq_n_u32(0);   // accumulated byte sums across blocks
        uint32x4_t v_w = vdupq_n_u32(0);    // accumulated weighted byte sums

        // Initial s1 contributes 16 * blocks * s1 to s2.
        s2 += (uint32_t)(chunk * (size_t)s1);

        // Inner sub-batches of up to 16 blocks (256 bytes) keep u16 lanes strictly below 65535:
        //   max u16 lane of v_w16 = 16 * (16 * 255) = 65280 <= 65535 (exact, zero overflow!).
        // Wait: 16 blocks * 16 weight * 255 = 65280 <= 65535; even safer: 8 blocks = 32640!
        size_t rem_blocks = blocks;
        while (rem_blocks > 0) {
            size_t sub = rem_blocks < 8 ? rem_blocks : 8;
            rem_blocks -= sub;

            uint16x8_t acc_w = vdupq_n_u16(0);
            for (size_t b = 0; b < sub; ++b, buf += 16) {
                uint8x16_t d = vld1q_u8(buf);
                v_ps = vaddq_u32(v_ps, v_s1);
                // Sum 16 bytes into 4 u32 lanes via vpaddlq_u8 -> vpadalq_u16
                v_s1 = vpadalq_u16(v_s1, vpaddlq_u8(d));
                acc_w = vmlal_u8(acc_w, vget_low_u8(d), w_lo);
                acc_w = vmlal_u8(acc_w, vget_high_u8(d), w_hi);
            }
            v_w = vpadalq_u16(v_w, acc_w);
        }

        uint32_t sum_s1 = vaddvq_u32(v_s1);
        uint32_t sum_ps = vaddvq_u32(v_ps);
        uint32_t sum_w = vaddvq_u32(v_w);
        s1 += sum_s1;
        s2 += sum_ps * 16u + sum_w;
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
        len -= chunk;
    }

    if (len > 0) {
        for (size_t i = 0; i < len; ++i) {
            s1 += buf[i];
            s2 += s1;
        }
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
    }
    return (s2 << 16) | s1;
}
#endif

#if defined(__x86_64__)
__attribute__((target("ssse3")))
static uint32_t aemi_adler32_ssse3(uint32_t adler, const uint8_t *buf, size_t len) {
    uint32_t s1 = adler & 0xFFFFu;
    uint32_t s2 = (adler >> 16) & 0xFFFFu;

    const __m128i zero = _mm_setzero_si128();
    const __m128i ones = _mm_set1_epi16(1);
    const __m128i tap1 = _mm_setr_epi8(16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1);

    while (len >= 16) {
        size_t blocks = len / 16;
        if (blocks > ADLER_NMAX_SIMD / 16) {
            blocks = ADLER_NMAX_SIMD / 16;
        }
        size_t chunk = blocks * 16;

        __m128i v_ps = zero;
        __m128i v_s1 = zero;
        __m128i v_w = zero;
        s2 += (uint32_t)(chunk * (size_t)s1);

        for (size_t b = 0; b < blocks; ++b, buf += 16) {
            __m128i d = _mm_loadu_si128((const __m128i *)(const void *)buf);
            v_ps = _mm_add_epi32(v_ps, v_s1);
            // SAD against zero puts byte sum of bytes 0..7 in lane 0 (u64) and 8..15 in lane 1 (u64)
            v_s1 = _mm_add_epi32(v_s1, _mm_sad_epu8(d, zero));
            // maddubs: unsigned bytes * signed weights (16..1) -> 8 signed i16, max 255*(16+15)=7905
            __m128i prod = _mm_maddubs_epi16(d, tap1);
            // madd_epi16 with 1s -> 4 i32 sums
            v_w = _mm_add_epi32(v_w, _mm_madd_epi16(prod, ones));
        }

        // Horizontal sums
        __m128i s1_hi = _mm_unpackhi_epi64(v_s1, v_s1);
        uint32_t sum_s1 = (uint32_t)_mm_cvtsi128_si32(_mm_add_epi32(v_s1, s1_hi));

        __m128i ps_hi = _mm_unpackhi_epi64(v_ps, v_ps);
        uint32_t sum_ps = (uint32_t)_mm_cvtsi128_si32(_mm_add_epi32(v_ps, ps_hi));

        __m128i w1 = _mm_add_epi32(v_w, _mm_srli_si128(v_w, 8));
        __m128i w2 = _mm_add_epi32(w1, _mm_srli_si128(w1, 4));
        uint32_t sum_w = (uint32_t)_mm_cvtsi128_si32(w2);

        s1 += sum_s1;
        s2 += sum_ps * 16u + sum_w;
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
        len -= chunk;
    }

    if (len > 0) {
        for (size_t i = 0; i < len; ++i) {
            s1 += buf[i];
            s2 += s1;
        }
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
    }
    return (s2 << 16) | s1;
}

__attribute__((target("avx2")))
static uint32_t aemi_adler32_avx2(uint32_t adler, const uint8_t *buf, size_t len) {
    uint32_t s1 = adler & 0xFFFFu;
    uint32_t s2 = (adler >> 16) & 0xFFFFu;

    const __m256i zero = _mm256_setzero_si256();
    const __m256i ones = _mm256_set1_epi16(1);
    const __m256i tap = _mm256_setr_epi8(
        32, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17,
        16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1);

    while (len >= 32) {
        size_t blocks = len / 32;
        if (blocks > ADLER_NMAX_SIMD / 32) {
            blocks = ADLER_NMAX_SIMD / 32;
        }
        size_t chunk = blocks * 32;

        __m256i v_ps = zero;
        __m256i v_s1 = zero;
        __m256i v_w = zero;
        s2 += (uint32_t)(chunk * (size_t)s1);

        for (size_t b = 0; b < blocks; ++b, buf += 32) {
            __m256i d = _mm256_loadu_si256((const __m256i *)(const void *)buf);
            v_ps = _mm256_add_epi32(v_ps, v_s1);
            v_s1 = _mm256_add_epi32(v_s1, _mm256_sad_epu8(d, zero));
            __m256i prod = _mm256_maddubs_epi16(d, tap);
            v_w = _mm256_add_epi32(v_w, _mm256_madd_epi16(prod, ones));
        }

        // Collapse 256 -> 128
        __m128i s1_128 = _mm_add_epi32(_mm256_castsi256_si128(v_s1), _mm256_extracti128_si256(v_s1, 1));
        uint32_t sum_s1 = (uint32_t)_mm_cvtsi128_si32(_mm_add_epi32(s1_128, _mm_unpackhi_epi64(s1_128, s1_128)));

        __m128i ps_128 = _mm_add_epi32(_mm256_castsi256_si128(v_ps), _mm256_extracti128_si256(v_ps, 1));
        uint32_t sum_ps = (uint32_t)_mm_cvtsi128_si32(_mm_add_epi32(ps_128, _mm_unpackhi_epi64(ps_128, ps_128)));

        __m128i w_128 = _mm_add_epi32(_mm256_castsi256_si128(v_w), _mm256_extracti128_si256(v_w, 1));
        w_128 = _mm_add_epi32(w_128, _mm_srli_si128(w_128, 8));
        w_128 = _mm_add_epi32(w_128, _mm_srli_si128(w_128, 4));
        uint32_t sum_w = (uint32_t)_mm_cvtsi128_si32(w_128);

        s1 += sum_s1;
        s2 += sum_ps * 32u + sum_w;
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
        len -= chunk;
    }

    if (len > 0) {
        for (size_t i = 0; i < len; ++i) {
            s1 += buf[i];
            s2 += s1;
        }
        s1 %= ADLER_BASE;
        s2 %= ADLER_BASE;
    }
    return (s2 << 16) | s1;
}
#endif

uint32_t aemi_adler32_update(uint32_t adler, const uint8_t *buf, size_t len) {
    if (buf == NULL || len == 0) {
        return adler;
    }
#if defined(__aarch64__)
    if (len >= 16) {
        return aemi_adler32_neon(adler, buf, len);
    }
#elif defined(__x86_64__)
    if (len >= 32 && aemi_cpu_has(AEMI_CPU_AVX2)) {
        return aemi_adler32_avx2(adler, buf, len);
    }
    if (len >= 16 && aemi_cpu_has(AEMI_CPU_SSSE3)) {
        return aemi_adler32_ssse3(adler, buf, len);
    }
#endif
    return aemi_adler32_update_scalar(adler, buf, len);
}
