//
//  aemi_keccak_x86.c
//  CAemiMLKEM
//
//  x86-64 AVX2 4-way parallel Keccak-f[1600] over four independent 25-word states in 256-bit YMM registers.
//

#include "aemi_mlkem_internal.h"

#if defined(__x86_64__)

#include <immintrin.h>

static const uint64_t keccak_rc_avx2[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL, 0x800000000000808aULL, 0x8000000080008000ULL,
    0x000000000000808bULL, 0x0000000080000001ULL, 0x8000000080008081ULL, 0x8000000000008009ULL,
    0x000000000000008aULL, 0x0000000000000088ULL, 0x0000000080008009ULL, 0x000000008000000aULL,
    0x000000008000808bULL, 0x800000000000008bULL, 0x8000000000008089ULL, 0x8000000000008003ULL,
    0x8000000000008002ULL, 0x8000000000000080ULL, 0x000000000000800aULL, 0x800000008000000aULL,
    0x8000000080008081ULL, 0x8000000000008080ULL, 0x0000000080000001ULL, 0x8000000080008008ULL
};

__attribute__((target("avx2")))
static inline __m256i avx2_rol64(__m256i x, int r) {
    return _mm256_xor_si256(_mm256_slli_epi64(x, r), _mm256_srli_epi64(x, 64 - r));
}

__attribute__((target("avx2")))
void aemi_keccak_f1600_x4_avx2(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25]) {
    __m256i a[25];
    for (size_t i = 0; i < 25u; i++) {
        a[i] = _mm256_set_epi64x((long long)s3[i], (long long)s2[i], (long long)s1[i], (long long)s0[i]);
    }

    for (size_t round = 0; round < 24u; round++) {
        __m256i c0 = _mm256_xor_si256(a[0], _mm256_xor_si256(a[5], _mm256_xor_si256(a[10], _mm256_xor_si256(a[15], a[20]))));
        __m256i c1 = _mm256_xor_si256(a[1], _mm256_xor_si256(a[6], _mm256_xor_si256(a[11], _mm256_xor_si256(a[16], a[21]))));
        __m256i c2 = _mm256_xor_si256(a[2], _mm256_xor_si256(a[7], _mm256_xor_si256(a[12], _mm256_xor_si256(a[17], a[22]))));
        __m256i c3 = _mm256_xor_si256(a[3], _mm256_xor_si256(a[8], _mm256_xor_si256(a[13], _mm256_xor_si256(a[18], a[23]))));
        __m256i c4 = _mm256_xor_si256(a[4], _mm256_xor_si256(a[9], _mm256_xor_si256(a[14], _mm256_xor_si256(a[19], a[24]))));

        __m256i d0 = _mm256_xor_si256(c4, avx2_rol64(c1, 1));
        __m256i d1 = _mm256_xor_si256(c0, avx2_rol64(c2, 1));
        __m256i d2 = _mm256_xor_si256(c1, avx2_rol64(c3, 1));
        __m256i d3 = _mm256_xor_si256(c2, avx2_rol64(c4, 1));
        __m256i d4 = _mm256_xor_si256(c3, avx2_rol64(c0, 1));

        __m256i b[25];
        b[0]  = _mm256_xor_si256(a[0], d0);
        b[1]  = avx2_rol64(_mm256_xor_si256(a[6], d1), 44);
        b[2]  = avx2_rol64(_mm256_xor_si256(a[12], d2), 43);
        b[3]  = avx2_rol64(_mm256_xor_si256(a[18], d3), 21);
        b[4]  = avx2_rol64(_mm256_xor_si256(a[24], d4), 14);

        b[5]  = avx2_rol64(_mm256_xor_si256(a[3], d3), 28);
        b[6]  = avx2_rol64(_mm256_xor_si256(a[9], d4), 20);
        b[7]  = avx2_rol64(_mm256_xor_si256(a[10], d0), 3);
        b[8]  = avx2_rol64(_mm256_xor_si256(a[16], d1), 45);
        b[9]  = avx2_rol64(_mm256_xor_si256(a[22], d2), 61);

        b[10] = avx2_rol64(_mm256_xor_si256(a[1], d1), 1);
        b[11] = avx2_rol64(_mm256_xor_si256(a[7], d2), 6);
        b[12] = avx2_rol64(_mm256_xor_si256(a[13], d3), 25);
        b[13] = avx2_rol64(_mm256_xor_si256(a[19], d4), 8);
        b[14] = avx2_rol64(_mm256_xor_si256(a[20], d0), 18);

        b[15] = avx2_rol64(_mm256_xor_si256(a[4], d4), 27);
        b[16] = avx2_rol64(_mm256_xor_si256(a[5], d0), 36);
        b[17] = avx2_rol64(_mm256_xor_si256(a[11], d1), 10);
        b[18] = avx2_rol64(_mm256_xor_si256(a[17], d2), 15);
        b[19] = avx2_rol64(_mm256_xor_si256(a[23], d3), 56);

        b[20] = avx2_rol64(_mm256_xor_si256(a[2], d2), 62);
        b[21] = avx2_rol64(_mm256_xor_si256(a[8], d3), 55);
        b[22] = avx2_rol64(_mm256_xor_si256(a[14], d4), 39);
        b[23] = avx2_rol64(_mm256_xor_si256(a[15], d0), 41);
        b[24] = avx2_rol64(_mm256_xor_si256(a[21], d1), 2);

        for (size_t row = 0; row < 25u; row += 5u) {
            a[row + 0u] = _mm256_xor_si256(b[row + 0u], _mm256_andnot_si256(b[row + 1u], b[row + 2u]));
            a[row + 1u] = _mm256_xor_si256(b[row + 1u], _mm256_andnot_si256(b[row + 2u], b[row + 3u]));
            a[row + 2u] = _mm256_xor_si256(b[row + 2u], _mm256_andnot_si256(b[row + 3u], b[row + 4u]));
            a[row + 3u] = _mm256_xor_si256(b[row + 3u], _mm256_andnot_si256(b[row + 4u], b[row + 0u]));
            a[row + 4u] = _mm256_xor_si256(b[row + 4u], _mm256_andnot_si256(b[row + 0u], b[row + 1u]));
        }
        a[0] = _mm256_xor_si256(a[0], _mm256_set1_epi64x((long long)keccak_rc_avx2[round]));
    }

    uint64_t tmp[4];
    for (size_t i = 0; i < 25u; i++) {
        _mm256_storeu_si256((__m256i *)tmp, a[i]);
        s0[i] = tmp[0];
        s1[i] = tmp[1];
        s2[i] = tmp[2];
        s3[i] = tmp[3];
    }
}

#else
typedef int aemi_keccak_x86_unused_t;
#endif
