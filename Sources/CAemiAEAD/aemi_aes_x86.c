//
//  aemi_aes_x86.c
//  CAemiAEAD
//
//  x86-64 AES-NI + PCLMULQDQ hardware AES-128/256 CTR (4-block interleaved) and 4-block aggregated
//  Karatsuba PCLMULQDQ GHASH with 2-CLMUL reduction.
//

#include "aemi_aead_internal.h"

#if defined(__x86_64__)

#include <immintrin.h>
#include <string.h>

__attribute__((target("aes,pclmul,sse4.1")))
static inline __m128i x86_aes_encrypt_one(const aemi_aes_gcm_ctx_t *ctx, __m128i s) {
    const uint32_t nr = ctx->rounds;
    s = _mm_xor_si128(s, _mm_loadu_si128((const __m128i *)ctx->round_keys[0]));
    for (uint32_t r = 1u; r < nr; r++) {
        s = _mm_aesenc_si128(s, _mm_loadu_si128((const __m128i *)ctx->round_keys[r]));
    }
    return _mm_aesenclast_si128(s, _mm_loadu_si128((const __m128i *)ctx->round_keys[nr]));
}

__attribute__((target("aes,pclmul,sse4.1")))
void aemi_aes_encrypt_block_x86(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    _mm_storeu_si128((__m128i *)out, x86_aes_encrypt_one(ctx, _mm_loadu_si128((const __m128i *)in)));
}

__attribute__((target("aes,pclmul,sse4.1")))
void aemi_aes_ctr_xor_x86(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    uint8_t b0[16], b1[16], b2[16], b3[16];
    memcpy(b0, nonce, 12u);
    memcpy(b1, nonce, 12u);
    memcpy(b2, nonce, 12u);
    memcpy(b3, nonce, 12u);

    __m128i rk[15];
    const uint32_t nr = ctx->rounds;
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = _mm_loadu_si128((const __m128i *)ctx->round_keys[r]);
    }

    while (len >= 64u) {
        aead_store32_be(b0 + 12u, counter + 0u);
        aead_store32_be(b1 + 12u, counter + 1u);
        aead_store32_be(b2 + 12u, counter + 2u);
        aead_store32_be(b3 + 12u, counter + 3u);
        counter += 4u;

        __m128i s0 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)b0), rk[0]);
        __m128i s1 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)b1), rk[0]);
        __m128i s2 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)b2), rk[0]);
        __m128i s3 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)b3), rk[0]);

        for (uint32_t r = 1u; r < nr; r++) {
            s0 = _mm_aesenc_si128(s0, rk[r]);
            s1 = _mm_aesenc_si128(s1, rk[r]);
            s2 = _mm_aesenc_si128(s2, rk[r]);
            s3 = _mm_aesenc_si128(s3, rk[r]);
        }
        s0 = _mm_aesenclast_si128(s0, rk[nr]);
        s1 = _mm_aesenclast_si128(s1, rk[nr]);
        s2 = _mm_aesenclast_si128(s2, rk[nr]);
        s3 = _mm_aesenclast_si128(s3, rk[nr]);

        _mm_storeu_si128((__m128i *)(out + 0u), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(in + 0u)), s0));
        _mm_storeu_si128((__m128i *)(out + 16u), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(in + 16u)), s1));
        _mm_storeu_si128((__m128i *)(out + 32u), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(in + 32u)), s2));
        _mm_storeu_si128((__m128i *)(out + 48u), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(in + 48u)), s3));

        in += 64u;
        out += 64u;
        len -= 64u;
    }

    while (len >= 16u) {
        aead_store32_be(b0 + 12u, counter++);
        const __m128i ks = x86_aes_encrypt_one(ctx, _mm_loadu_si128((const __m128i *)b0));
        _mm_storeu_si128((__m128i *)out, _mm_xor_si128(_mm_loadu_si128((const __m128i *)in), ks));
        in += 16u;
        out += 16u;
        len -= 16u;
    }

    if (len > 0u) {
        uint8_t ks_bytes[16];
        aead_store32_be(b0 + 12u, counter);
        _mm_storeu_si128((__m128i *)ks_bytes, x86_aes_encrypt_one(ctx, _mm_loadu_si128((const __m128i *)b0)));
        for (size_t i = 0u; i < len; i++) {
            out[i] = (uint8_t)(in[i] ^ ks_bytes[i]);
        }
        aemi_aead_wipe(ks_bytes, sizeof(ks_bytes));
    }
}

__attribute__((target("aes,pclmul,sse4.1")))
static inline __m128i load_be_m128i(const uint8_t *p) {
    return _mm_set_epi64x((long long)aead_load64_be(p), (long long)aead_load64_be(p + 8u));
}

__attribute__((target("aes,pclmul,sse4.1")))
static inline void x86_karatsuba_acc(
    __m128i x, __m128i h, __m128i *acc_lo, __m128i *acc_hi, __m128i *acc_mid
) {
    *acc_lo = _mm_xor_si128(*acc_lo, _mm_clmulepi64_si128(x, h, 0x00));
    *acc_hi = _mm_xor_si128(*acc_hi, _mm_clmulepi64_si128(x, h, 0x11));
    const __m128i x_xor = _mm_xor_si128(x, _mm_srli_si128(x, 8));
    const __m128i h_xor = _mm_xor_si128(h, _mm_srli_si128(h, 8));
    *acc_mid = _mm_xor_si128(*acc_mid, _mm_clmulepi64_si128(x_xor, h_xor, 0x00));
}

__attribute__((target("aes,pclmul,sse4.1")))
static inline __m128i x86_finish_karatsuba_reduce(__m128i lo, __m128i hi, __m128i mid_sum) {
    const __m128i mid = _mm_xor_si128(mid_sum, _mm_xor_si128(lo, hi));
    lo = _mm_xor_si128(lo, _mm_slli_si128(mid, 8));
    hi = _mm_xor_si128(hi, _mm_srli_si128(mid, 8));

    const __m128i poly = _mm_set_epi64x(0, (long long)0xc200000000000000ULL);
    const __m128i t1 = _mm_clmulepi64_si128(lo, poly, 0x00);
    // lo1 = lo.hi ^ t1.lo; hi_mid = hi ^ [lo1, t1.hi ^ lo.lo]
    const __m128i lo_swapped = _mm_shuffle_epi32(lo, 0x4e);
    const __m128i lo_reduced = _mm_xor_si128(lo_swapped, t1);  // lane 0 = lo1, lane 1 = lo0 ^ t1.hi
    const __m128i t2 = _mm_clmulepi64_si128(lo_reduced, poly, 0x00);
    const __m128i lo_reduced_swapped = _mm_shuffle_epi32(lo_reduced, 0x4e);  // lane 0 = lo0 ^ t1.hi, lane 1 = lo1
    return _mm_xor_si128(hi, _mm_xor_si128(lo_reduced_swapped, t2));
}

__attribute__((target("aes,pclmul,sse4.1")))
void aemi_ghash_update_x86(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
) {
    __m128i y = _mm_set_epi64x((long long)*y_hi, (long long)*y_lo);
    const __m128i h1 = _mm_set_epi64x((long long)ctx->h_ref_hi[0], (long long)ctx->h_ref_lo[0]);
    const __m128i h2 = _mm_set_epi64x((long long)ctx->h_ref_hi[1], (long long)ctx->h_ref_lo[1]);
    const __m128i h3 = _mm_set_epi64x((long long)ctx->h_ref_hi[2], (long long)ctx->h_ref_lo[2]);
    const __m128i h4 = _mm_set_epi64x((long long)ctx->h_ref_hi[3], (long long)ctx->h_ref_lo[3]);

    while (len >= 64u) {
        const __m128i x0 = _mm_xor_si128(y, load_be_m128i(data + 0u));
        const __m128i x1 = load_be_m128i(data + 16u);
        const __m128i x2 = load_be_m128i(data + 32u);
        const __m128i x3 = load_be_m128i(data + 48u);

        __m128i lo = _mm_setzero_si128(), hi = _mm_setzero_si128(), mid = _mm_setzero_si128();
        x86_karatsuba_acc(x0, h4, &lo, &hi, &mid);
        x86_karatsuba_acc(x1, h3, &lo, &hi, &mid);
        x86_karatsuba_acc(x2, h2, &lo, &hi, &mid);
        x86_karatsuba_acc(x3, h1, &lo, &hi, &mid);
        y = x86_finish_karatsuba_reduce(lo, hi, mid);

        data += 64u;
        len -= 64u;
    }

    while (len >= 16u) {
        const __m128i x = _mm_xor_si128(y, load_be_m128i(data));
        __m128i lo = _mm_setzero_si128(), hi = _mm_setzero_si128(), mid = _mm_setzero_si128();
        x86_karatsuba_acc(x, h1, &lo, &hi, &mid);
        y = x86_finish_karatsuba_reduce(lo, hi, mid);
        data += 16u;
        len -= 16u;
    }

    if (len > 0u) {
        uint8_t tail[16];
        memset(tail, 0, sizeof(tail));
        memcpy(tail, data, len);
        const __m128i x = _mm_xor_si128(y, load_be_m128i(tail));
        __m128i lo = _mm_setzero_si128(), hi = _mm_setzero_si128(), mid = _mm_setzero_si128();
        x86_karatsuba_acc(x, h1, &lo, &hi, &mid);
        y = x86_finish_karatsuba_reduce(lo, hi, mid);
        aemi_aead_wipe(tail, sizeof(tail));
    }

    *y_lo = (uint64_t)_mm_cvtsi128_si64(y);
    *y_hi = (uint64_t)_mm_extract_epi64(y, 1);
}

#else
typedef int aemi_aes_x86_unused_t;
#endif
