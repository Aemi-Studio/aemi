//
//  aemi_chacha_x86.c
//  CAemiAEAD
//
//  x86-64 AVX2 8-block parallel RFC 8439 ChaCha20 (512 bytes per 20-round iteration).
//

#include "aemi_aead_internal.h"

#if defined(__x86_64__)

#include <immintrin.h>

__attribute__((target("avx2")))
static inline __m256i avx2_rotl32(__m256i x, int n) {
    return _mm256_or_si256(_mm256_slli_epi32(x, n), _mm256_srli_epi32(x, 32 - n));
}

#define AVX2_QR(a, b, c, d)                                       \
    do {                                                          \
        a = _mm256_add_epi32(a, b); d = _mm256_xor_si256(d, a); d = avx2_rotl32(d, 16); \
        c = _mm256_add_epi32(c, d); b = _mm256_xor_si256(b, c); b = avx2_rotl32(b, 12); \
        a = _mm256_add_epi32(a, b); d = _mm256_xor_si256(d, a); d = avx2_rotl32(d, 8);  \
        c = _mm256_add_epi32(c, d); b = _mm256_xor_si256(b, c); b = avx2_rotl32(b, 7);  \
    } while (0)

__attribute__((target("avx2")))
static inline void avx2_transpose_xor_8x4(
    uint8_t *out, const uint8_t *in, size_t offset,
    __m256i v0, __m256i v1, __m256i v2, __m256i v3
) {
    const __m256i t0 = _mm256_unpacklo_epi32(v0, v1);
    const __m256i t1 = _mm256_unpackhi_epi32(v0, v1);
    const __m256i t2 = _mm256_unpacklo_epi32(v2, v3);
    const __m256i t3 = _mm256_unpackhi_epi32(v2, v3);

    const __m256i r0 = _mm256_unpacklo_epi64(t0, t2);  // lo128 = blk0, hi128 = blk4
    const __m256i r1 = _mm256_unpackhi_epi64(t0, t2);  // lo128 = blk1, hi128 = blk5
    const __m256i r2 = _mm256_unpacklo_epi64(t1, t3);  // lo128 = blk2, hi128 = blk6
    const __m256i r3 = _mm256_unpackhi_epi64(t1, t3);  // lo128 = blk3, hi128 = blk7

    const __m128i blks[8] = {
        _mm256_castsi256_si128(r0), _mm256_castsi256_si128(r1),
        _mm256_castsi256_si128(r2), _mm256_castsi256_si128(r3),
        _mm256_extracti128_si256(r0, 1), _mm256_extracti128_si256(r1, 1),
        _mm256_extracti128_si256(r2, 1), _mm256_extracti128_si256(r3, 1)
    };
    for (size_t i = 0u; i < 8u; i++) {
        const size_t pos = i * 64u + offset;
        _mm_storeu_si128((__m128i *)(out + pos), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(in + pos)), blks[i]));
    }
}

__attribute__((target("avx2")))
void aemi_chacha20_xor_avx2(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    const __m256i s0 = _mm256_set1_epi32(0x61707865);
    const __m256i s1 = _mm256_set1_epi32(0x3320646e);
    const __m256i s2 = _mm256_set1_epi32(0x79622d32);
    const __m256i s3 = _mm256_set1_epi32(0x6b206574);
    const __m256i s4 = _mm256_set1_epi32((int)aead_load32_le(key + 0u));
    const __m256i s5 = _mm256_set1_epi32((int)aead_load32_le(key + 4u));
    const __m256i s6 = _mm256_set1_epi32((int)aead_load32_le(key + 8u));
    const __m256i s7 = _mm256_set1_epi32((int)aead_load32_le(key + 12u));
    const __m256i s8 = _mm256_set1_epi32((int)aead_load32_le(key + 16u));
    const __m256i s9 = _mm256_set1_epi32((int)aead_load32_le(key + 20u));
    const __m256i s10 = _mm256_set1_epi32((int)aead_load32_le(key + 24u));
    const __m256i s11 = _mm256_set1_epi32((int)aead_load32_le(key + 28u));
    const __m256i s13 = _mm256_set1_epi32((int)aead_load32_le(nonce + 0u));
    const __m256i s14 = _mm256_set1_epi32((int)aead_load32_le(nonce + 4u));
    const __m256i s15 = _mm256_set1_epi32((int)aead_load32_le(nonce + 8u));
    const __m256i step = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);

    while (len >= 512u) {
        const __m256i s12 = _mm256_add_epi32(_mm256_set1_epi32((int)counter), step);
        __m256i x0 = s0, x1 = s1, x2 = s2, x3 = s3;
        __m256i x4 = s4, x5 = s5, x6 = s6, x7 = s7;
        __m256i x8 = s8, x9 = s9, x10 = s10, x11 = s11;
        __m256i x12 = s12, x13 = s13, x14 = s14, x15 = s15;

        for (int r = 0; r < 10; r++) {
            AVX2_QR(x0, x4, x8, x12);
            AVX2_QR(x1, x5, x9, x13);
            AVX2_QR(x2, x6, x10, x14);
            AVX2_QR(x3, x7, x11, x15);
            AVX2_QR(x0, x5, x10, x15);
            AVX2_QR(x1, x6, x11, x12);
            AVX2_QR(x2, x7, x8, x13);
            AVX2_QR(x3, x4, x9, x14);
        }

        avx2_transpose_xor_8x4(out, in, 0u, _mm256_add_epi32(x0, s0), _mm256_add_epi32(x1, s1), _mm256_add_epi32(x2, s2), _mm256_add_epi32(x3, s3));
        avx2_transpose_xor_8x4(out, in, 16u, _mm256_add_epi32(x4, s4), _mm256_add_epi32(x5, s5), _mm256_add_epi32(x6, s6), _mm256_add_epi32(x7, s7));
        avx2_transpose_xor_8x4(out, in, 32u, _mm256_add_epi32(x8, s8), _mm256_add_epi32(x9, s9), _mm256_add_epi32(x10, s10), _mm256_add_epi32(x11, s11));
        avx2_transpose_xor_8x4(out, in, 48u, _mm256_add_epi32(x12, s12), _mm256_add_epi32(x13, s13), _mm256_add_epi32(x14, s14), _mm256_add_epi32(x15, s15));

        counter += 8u;
        in += 512u;
        out += 512u;
        len -= 512u;
    }

    if (len > 0u) {
        aemi_chacha20_xor_scalar(key, nonce, counter, in, out, len);
    }
}

#else
typedef int aemi_chacha_x86_unused_t;
#endif
