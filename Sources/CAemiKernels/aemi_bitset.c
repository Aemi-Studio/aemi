//
//  aemi_bitset.c
//  CAemiKernels
//
//  Fused SIMD 64-bit bitset AND/OR + popcount kernels for RoaringBitmap 8 KB containers and
//  FormalConceptLattice intersections. Computes bitwise results and exact cardinality in one
//  memory pass using ARM64 NEON (`vcntq_u8` + `vpadalq_u8` widening accumulators) or x86-64 AVX2
//  (Muła–Kurz–Lemire `pshufb` nibble-LUT popcount, ACM TACO 2018).
//

#include "CAemiKernels.h"

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

// MARK: - Scalar references (differential-test oracles)

size_t aemi_bitset_and_popcnt_u64_scalar(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    size_t pop = 0;
    for (size_t i = 0; i < word_count; ++i) {
        const uint64_t w = a[i] & b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}

size_t aemi_bitset_or_popcnt_u64_scalar(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    size_t pop = 0;
    for (size_t i = 0; i < word_count; ++i) {
        const uint64_t w = a[i] | b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}

// MARK: - ARM64 NEON implementations

#if defined(__aarch64__)
static size_t bitset_and_neon_impl(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    size_t i = 0;
    uint64x2_t total = vdupq_n_u64(0);

    // Process 8 u64 words (64 bytes) per iteration with widening byte->u16->u32->u64 accumulators.
    while (i + 8 <= word_count) {
        uint16x8_t acc16 = vdupq_n_u16(0);
        // Up to 30 chunks of 8 words (4*8 = 32 max per byte lane * 30 = 960 < 65535) before widening.
        size_t chunk_end = i + 240;
        if (chunk_end > word_count) chunk_end = word_count & ~(size_t)7;
        for (; i < chunk_end; i += 8) {
            const uint64x2_t r0 = vandq_u64(vld1q_u64(a + i), vld1q_u64(b + i));
            const uint64x2_t r1 = vandq_u64(vld1q_u64(a + i + 2), vld1q_u64(b + i + 2));
            const uint64x2_t r2 = vandq_u64(vld1q_u64(a + i + 4), vld1q_u64(b + i + 4));
            const uint64x2_t r3 = vandq_u64(vld1q_u64(a + i + 6), vld1q_u64(b + i + 6));
            vst1q_u64(dst + i, r0);
            vst1q_u64(dst + i + 2, r1);
            vst1q_u64(dst + i + 4, r2);
            vst1q_u64(dst + i + 6, r3);
            const uint8x16_t c0 = vcntq_u8(vreinterpretq_u8_u64(r0));
            const uint8x16_t c1 = vcntq_u8(vreinterpretq_u8_u64(r1));
            const uint8x16_t c2 = vcntq_u8(vreinterpretq_u8_u64(r2));
            const uint8x16_t c3 = vcntq_u8(vreinterpretq_u8_u64(r3));
            const uint8x16_t sum8 = vaddq_u8(vaddq_u8(c0, c1), vaddq_u8(c2, c3));
            acc16 = vpadalq_u8(acc16, sum8);
        }
        total = vpadalq_u32(total, vpaddlq_u16(acc16));
    }

    size_t pop = (size_t)(vgetq_lane_u64(total, 0) + vgetq_lane_u64(total, 1));
    for (; i < word_count; ++i) {
        const uint64_t w = a[i] & b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}

static size_t bitset_or_neon_impl(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    size_t i = 0;
    uint64x2_t total = vdupq_n_u64(0);

    while (i + 8 <= word_count) {
        uint16x8_t acc16 = vdupq_n_u16(0);
        size_t chunk_end = i + 240;
        if (chunk_end > word_count) chunk_end = word_count & ~(size_t)7;
        for (; i < chunk_end; i += 8) {
            const uint64x2_t r0 = vorrq_u64(vld1q_u64(a + i), vld1q_u64(b + i));
            const uint64x2_t r1 = vorrq_u64(vld1q_u64(a + i + 2), vld1q_u64(b + i + 2));
            const uint64x2_t r2 = vorrq_u64(vld1q_u64(a + i + 4), vld1q_u64(b + i + 4));
            const uint64x2_t r3 = vorrq_u64(vld1q_u64(a + i + 6), vld1q_u64(b + i + 6));
            vst1q_u64(dst + i, r0);
            vst1q_u64(dst + i + 2, r1);
            vst1q_u64(dst + i + 4, r2);
            vst1q_u64(dst + i + 6, r3);
            const uint8x16_t c0 = vcntq_u8(vreinterpretq_u8_u64(r0));
            const uint8x16_t c1 = vcntq_u8(vreinterpretq_u8_u64(r1));
            const uint8x16_t c2 = vcntq_u8(vreinterpretq_u8_u64(r2));
            const uint8x16_t c3 = vcntq_u8(vreinterpretq_u8_u64(r3));
            const uint8x16_t sum8 = vaddq_u8(vaddq_u8(c0, c1), vaddq_u8(c2, c3));
            acc16 = vpadalq_u8(acc16, sum8);
        }
        total = vpadalq_u32(total, vpaddlq_u16(acc16));
    }

    size_t pop = (size_t)(vgetq_lane_u64(total, 0) + vgetq_lane_u64(total, 1));
    for (; i < word_count; ++i) {
        const uint64_t w = a[i] | b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}
#endif

// MARK: - x86-64 AVX2 implementations (Muła–Kurz–Lemire pshufb popcount)

#if defined(__x86_64__)
__attribute__((target("avx2")))
static inline __m256i avx2_popcnt_bytes(__m256i v, __m256i lut, __m256i lo_mask) {
    const __m256i lo = _mm256_and_si256(v, lo_mask);
    const __m256i hi = _mm256_and_si256(_mm256_srli_epi16(v, 4), lo_mask);
    return _mm256_add_epi8(_mm256_shuffle_epi8(lut, lo), _mm256_shuffle_epi8(lut, hi));
}

__attribute__((target("avx2")))
static size_t bitset_and_avx2_impl(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    const __m256i lut = _mm256_setr_epi8(
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4,
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4);
    const __m256i lo_mask = _mm256_set1_epi8(0x0F);
    const __m256i zero = _mm256_setzero_si256();
    __m256i total = _mm256_setzero_si256();

    size_t i = 0;
    while (i + 4 <= word_count) {
        __m256i local = _mm256_setzero_si256();
        size_t chunk_end = i + 120;  // <= 30 vectors * 8 bits = 240 < 255
        if (chunk_end > word_count) chunk_end = word_count & ~(size_t)3;
        for (; i < chunk_end; i += 4) {
            const __m256i va = _mm256_loadu_si256((const __m256i *)(a + i));
            const __m256i vb = _mm256_loadu_si256((const __m256i *)(b + i));
            const __m256i vr = _mm256_and_si256(va, vb);
            _mm256_storeu_si256((__m256i *)(dst + i), vr);
            local = _mm256_add_epi8(local, avx2_popcnt_bytes(vr, lut, lo_mask));
        }
        total = _mm256_add_epi64(total, _mm256_sad_epu8(local, zero));
    }

    const __m128i lo128 = _mm256_castsi256_si128(total);
    const __m128i hi128 = _mm256_extracti128_si256(total, 1);
    const __m128i sum128 = _mm_add_epi64(lo128, hi128);
    size_t pop = (size_t)((uint64_t)_mm_cvtsi128_si64(sum128) + (uint64_t)_mm_cvtsi128_si64(_mm_srli_si128(sum128, 8)));
    for (; i < word_count; ++i) {
        const uint64_t w = a[i] & b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}

__attribute__((target("avx2")))
static size_t bitset_or_avx2_impl(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
    const __m256i lut = _mm256_setr_epi8(
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4,
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4);
    const __m256i lo_mask = _mm256_set1_epi8(0x0F);
    const __m256i zero = _mm256_setzero_si256();
    __m256i total = _mm256_setzero_si256();

    size_t i = 0;
    while (i + 4 <= word_count) {
        __m256i local = _mm256_setzero_si256();
        size_t chunk_end = i + 120;
        if (chunk_end > word_count) chunk_end = word_count & ~(size_t)3;
        for (; i < chunk_end; i += 4) {
            const __m256i va = _mm256_loadu_si256((const __m256i *)(a + i));
            const __m256i vb = _mm256_loadu_si256((const __m256i *)(b + i));
            const __m256i vr = _mm256_or_si256(va, vb);
            _mm256_storeu_si256((__m256i *)(dst + i), vr);
            local = _mm256_add_epi8(local, avx2_popcnt_bytes(vr, lut, lo_mask));
        }
        total = _mm256_add_epi64(total, _mm256_sad_epu8(local, zero));
    }

    const __m128i lo128 = _mm256_castsi256_si128(total);
    const __m128i hi128 = _mm256_extracti128_si256(total, 1);
    const __m128i sum128 = _mm_add_epi64(lo128, hi128);
    size_t pop = (size_t)((uint64_t)_mm_cvtsi128_si64(sum128) + (uint64_t)_mm_cvtsi128_si64(_mm_srli_si128(sum128, 8)));
    for (; i < word_count; ++i) {
        const uint64_t w = a[i] | b[i];
        dst[i] = w;
        pop += (size_t)__builtin_popcountll(w);
    }
    return pop;
}
#endif

// MARK: - Self-guarding named backends & runtime dispatch

size_t aemi_bitset_and_popcnt_u64_neon(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__aarch64__)
    return bitset_and_neon_impl(dst, a, b, word_count);
#else
    return aemi_bitset_and_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}

size_t aemi_bitset_and_popcnt_u64_avx2(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return bitset_and_avx2_impl(dst, a, b, word_count);
    }
    return aemi_bitset_and_popcnt_u64_scalar(dst, a, b, word_count);
#else
    return aemi_bitset_and_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}

size_t aemi_bitset_and_popcnt_u64(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__aarch64__)
    return bitset_and_neon_impl(dst, a, b, word_count);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return bitset_and_avx2_impl(dst, a, b, word_count);
    }
    return aemi_bitset_and_popcnt_u64_scalar(dst, a, b, word_count);
#else
    return aemi_bitset_and_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}

size_t aemi_bitset_or_popcnt_u64_neon(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__aarch64__)
    return bitset_or_neon_impl(dst, a, b, word_count);
#else
    return aemi_bitset_or_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}

size_t aemi_bitset_or_popcnt_u64_avx2(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return bitset_or_avx2_impl(dst, a, b, word_count);
    }
    return aemi_bitset_or_popcnt_u64_scalar(dst, a, b, word_count);
#else
    return aemi_bitset_or_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}

size_t aemi_bitset_or_popcnt_u64(
    uint64_t *dst, const uint64_t *a, const uint64_t *b, size_t word_count) {
#if defined(__aarch64__)
    return bitset_or_neon_impl(dst, a, b, word_count);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        return bitset_or_avx2_impl(dst, a, b, word_count);
    }
    return aemi_bitset_or_popcnt_u64_scalar(dst, a, b, word_count);
#else
    return aemi_bitset_or_popcnt_u64_scalar(dst, a, b, word_count);
#endif
}
