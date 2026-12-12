//
//  aemi_mlkem_x86.c
//  CAemiMLKEM
//
//  x86-64 AVX2 16-lane vectorized ML-KEM NTT, InvNTT, basemul, Barrett reduction, and Montgomery
//  conversion. Bit-for-bit identical to `aemi_mlkem_scalar.c`.
//

#include "aemi_mlkem_internal.h"

#if defined(__x86_64__)

#include <immintrin.h>

__attribute__((target("avx2")))
static inline __m256i avx2_fqmul(__m256i a, __m256i b) {
    const __m256i vq = _mm256_set1_epi16((short)AEMI_MLKEM_Q);
    const __m256i vqinv = _mm256_set1_epi16((short)AEMI_MLKEM_QINV);
    const __m256i lo = _mm256_mullo_epi16(a, b);
    const __m256i hi = _mm256_mulhi_epi16(a, b);
    const __m256i t = _mm256_mullo_epi16(lo, vqinv);
    const __m256i tq_hi = _mm256_mulhi_epi16(t, vq);
    return _mm256_sub_epi16(hi, tq_hi);
}

__attribute__((target("avx2")))
static inline __m256i avx2_barrett_reduce(__m256i a) {
    const __m256i vv = _mm256_set1_epi16(20159);
    const __m256i vq = _mm256_set1_epi16((short)AEMI_MLKEM_Q);
    const __m256i t = _mm256_mulhi_epi16(a, vv);
    const __m256i q_est = _mm256_srai_epi16(_mm256_add_epi16(t, _mm256_set1_epi16(512)), 10);
    return _mm256_sub_epi16(a, _mm256_mullo_epi16(q_est, vq));
}

__attribute__((target("avx2")))
void aemi_mlkem_ntt_avx2(int16_t r[256]) {
    size_t k = 1u;

    // Layers len = 128, 64, 32, 16: direct 16-lane butterflies.
    for (size_t len = 128u; len >= 16u; len >>= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const __m256i vzeta = _mm256_set1_epi16(aemi_mlkem_zetas[k++]);
            for (size_t j = start; j < start + len; j += 16u) {
                const __m256i a = _mm256_loadu_si256((const __m256i *)&r[j]);
                const __m256i b = _mm256_loadu_si256((const __m256i *)&r[j + len]);
                const __m256i t = avx2_fqmul(vzeta, b);
                _mm256_storeu_si256((__m256i *)&r[j], _mm256_add_epi16(a, t));
                _mm256_storeu_si256((__m256i *)&r[j + len], _mm256_sub_epi16(a, t));
            }
        }
    }

    // Layers len = 8, 4, 2: scalar butterflies (exact parity with scalar oracle).
    for (size_t len = 8u; len >= 2u; len >>= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16_t zeta = aemi_mlkem_zetas[k++];
            for (size_t j = start; j < start + len; j++) {
                const int16_t t = aemi_mlkem_mont_reduce((int32_t)zeta * (int32_t)r[j + len]);
                r[j + len] = (int16_t)(r[j] - t);
                r[j] = (int16_t)(r[j] + t);
            }
        }
    }
}

__attribute__((target("avx2")))
void aemi_mlkem_invntt_avx2(int16_t r[256]) {
    size_t k = 127u;

    // Layers len = 2, 4, 8
    for (size_t len = 2u; len <= 8u; len <<= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16_t zeta = aemi_mlkem_zetas[k--];
            for (size_t j = start; j < start + len; j++) {
                const int16_t t = r[j];
                r[j] = aemi_mlkem_barrett_reduce((int16_t)(t + r[j + len]));
                r[j + len] = aemi_mlkem_mont_reduce((int32_t)zeta * (int32_t)(int16_t)(r[j + len] - t));
            }
        }
    }

    // Layers len = 16, 32, 64, 128: direct 16-lane butterflies.
    for (size_t len = 16u; len <= 128u; len <<= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const __m256i vzeta = _mm256_set1_epi16(aemi_mlkem_zetas[k--]);
            for (size_t j = start; j < start + len; j += 16u) {
                const __m256i a = _mm256_loadu_si256((const __m256i *)&r[j]);
                const __m256i b = _mm256_loadu_si256((const __m256i *)&r[j + len]);
                _mm256_storeu_si256((__m256i *)&r[j], avx2_barrett_reduce(_mm256_add_epi16(a, b)));
                _mm256_storeu_si256((__m256i *)&r[j + len], avx2_fqmul(vzeta, _mm256_sub_epi16(b, a)));
            }
        }
    }

    const __m256i vf = _mm256_set1_epi16((short)AEMI_MLKEM_INVNTT_F);
    for (size_t j = 0u; j < 256u; j += 16u) {
        const __m256i v = _mm256_loadu_si256((const __m256i *)&r[j]);
        _mm256_storeu_si256((__m256i *)&r[j], avx2_fqmul(v, vf));
    }
}

__attribute__((target("avx2")))
void aemi_mlkem_basemul_acc_avx2(
    int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate
) {
    // Process 16 pairs (32 coefficients) per iteration.
    for (size_t i = 0u; i < 64u; i += 8u) {
        int16_t a_ev_arr[16], a_od_arr[16], b_ev_arr[16], b_od_arr[16], z_arr[16];
        for (size_t j = 0u; j < 8u; j++) {
            const size_t base = 4u * (i + j);
            const int16_t z = aemi_mlkem_zetas[64u + i + j];
            a_ev_arr[2u * j + 0u] = a[base + 0u];
            a_od_arr[2u * j + 0u] = a[base + 1u];
            b_ev_arr[2u * j + 0u] = b[base + 0u];
            b_od_arr[2u * j + 0u] = b[base + 1u];
            z_arr[2u * j + 0u] = z;

            a_ev_arr[2u * j + 1u] = a[base + 2u];
            a_od_arr[2u * j + 1u] = a[base + 3u];
            b_ev_arr[2u * j + 1u] = b[base + 2u];
            b_od_arr[2u * j + 1u] = b[base + 3u];
            z_arr[2u * j + 1u] = (int16_t)(-z);
        }
        const __m256i a_ev = _mm256_loadu_si256((const __m256i *)a_ev_arr);
        const __m256i a_od = _mm256_loadu_si256((const __m256i *)a_od_arr);
        const __m256i b_ev = _mm256_loadu_si256((const __m256i *)b_ev_arr);
        const __m256i b_od = _mm256_loadu_si256((const __m256i *)b_od_arr);
        const __m256i vz = _mm256_loadu_si256((const __m256i *)z_arr);

        const __m256i r_ev = _mm256_add_epi16(avx2_fqmul(avx2_fqmul(a_od, b_od), vz), avx2_fqmul(a_ev, b_ev));
        const __m256i r_od = _mm256_add_epi16(avx2_fqmul(a_ev, b_od), avx2_fqmul(a_od, b_ev));

        int16_t re[16], ro[16];
        _mm256_storeu_si256((__m256i *)re, r_ev);
        _mm256_storeu_si256((__m256i *)ro, r_od);
        for (size_t j = 0u; j < 16u; j++) {
            const size_t idx = 4u * i + 2u * j;
            if (accumulate) {
                out[idx + 0u] = (int16_t)(out[idx + 0u] + re[j]);
                out[idx + 1u] = (int16_t)(out[idx + 1u] + ro[j]);
            } else {
                out[idx + 0u] = re[j];
                out[idx + 1u] = ro[j];
            }
        }
    }
}

__attribute__((target("avx2")))
void aemi_mlkem_poly_reduce_avx2(int16_t r[256]) {
    for (size_t i = 0u; i < 256u; i += 16u) {
        const __m256i v = _mm256_loadu_si256((const __m256i *)&r[i]);
        _mm256_storeu_si256((__m256i *)&r[i], avx2_barrett_reduce(v));
    }
}

__attribute__((target("avx2")))
void aemi_mlkem_poly_tomont_avx2(int16_t r[256]) {
    const __m256i vr2 = _mm256_set1_epi16((short)AEMI_MLKEM_MONT_R2);
    for (size_t i = 0u; i < 256u; i += 16u) {
        const __m256i v = _mm256_loadu_si256((const __m256i *)&r[i]);
        _mm256_storeu_si256((__m256i *)&r[i], avx2_fqmul(v, vr2));
    }
}

#else
typedef int aemi_mlkem_x86_unused_t;
#endif
