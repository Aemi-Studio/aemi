//
//  aemi_aes_arm64.c
//  CAemiAEAD
//
//  ARM64 FEAT_AES + FEAT_PMULL hardware AES-128/256 CTR (4-block interleaved, zero store-forwarding
//  stalls) and 4-block aggregated Karatsuba PMULL GHASH kept entirely in NEON vector registers
//  (pmull / pmull2, rev64, ext — zero GPR <-> NEON crossings).
//

#include "aemi_aead_internal.h"

#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN

#include <arm_neon.h>
#include <string.h>

#if !defined(__ARM_FEATURE_AES) && defined(__clang__)
#define AEMI_ARM64_AES_ATTR __attribute__((target("aes")))
#elif !defined(__ARM_FEATURE_AES)
#define AEMI_ARM64_AES_ATTR __attribute__((target("+aes")))
#else
#define AEMI_ARM64_AES_ATTR
#endif

AEMI_ARM64_AES_ATTR
static inline uint8x16_t arm64_aes_encrypt_one(const aemi_aes_gcm_ctx_t *ctx, uint8x16_t s) {
    const uint32_t nr = ctx->rounds;
    for (uint32_t r = 0u; r < nr - 1u; r++) {
        s = vaesmcq_u8(vaeseq_u8(s, vld1q_u8(ctx->round_keys[r])));
    }
    s = vaeseq_u8(s, vld1q_u8(ctx->round_keys[nr - 1u]));
    return veorq_u8(s, vld1q_u8(ctx->round_keys[nr]));
}

AEMI_ARM64_AES_ATTR
void aemi_aes_encrypt_block_arm64(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    vst1q_u8(out, arm64_aes_encrypt_one(ctx, vld1q_u8(in)));
}

AEMI_ARM64_AES_ATTR
static inline uint8x16_t make_ctr_block(uint32x4_t nonce_vec, uint32_t ctr) {
    return vreinterpretq_u8_u32(vsetq_lane_u32(__builtin_bswap32(ctr), nonce_vec, 3));
}

AEMI_ARM64_AES_ATTR
void aemi_aes_ctr_xor_arm64(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    uint8_t base_blk[16] = {0};
    memcpy(base_blk, nonce, 12u);
    const uint32x4_t nonce_vec = vreinterpretq_u32_u8(vld1q_u8(base_blk));

    uint8x16_t rk[15];
    const uint32_t nr = ctx->rounds;
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = vld1q_u8(ctx->round_keys[r]);
    }

    // 4-block interleaved pipeline directly in NEON registers (no stack store-forwarding stalls).
    while (len >= 64u) {
        uint8x16_t s0 = make_ctr_block(nonce_vec, counter + 0u);
        uint8x16_t s1 = make_ctr_block(nonce_vec, counter + 1u);
        uint8x16_t s2 = make_ctr_block(nonce_vec, counter + 2u);
        uint8x16_t s3 = make_ctr_block(nonce_vec, counter + 3u);
        counter += 4u;

        for (uint32_t r = 0u; r < nr - 1u; r++) {
            const uint8x16_t k = rk[r];
            s0 = vaesmcq_u8(vaeseq_u8(s0, k));
            s1 = vaesmcq_u8(vaeseq_u8(s1, k));
            s2 = vaesmcq_u8(vaeseq_u8(s2, k));
            s3 = vaesmcq_u8(vaeseq_u8(s3, k));
        }
        const uint8x16_t k_pen = rk[nr - 1u];
        const uint8x16_t k_last = rk[nr];
        s0 = veorq_u8(vaeseq_u8(s0, k_pen), k_last);
        s1 = veorq_u8(vaeseq_u8(s1, k_pen), k_last);
        s2 = veorq_u8(vaeseq_u8(s2, k_pen), k_last);
        s3 = veorq_u8(vaeseq_u8(s3, k_pen), k_last);

        vst1q_u8(out + 0u, veorq_u8(vld1q_u8(in + 0u), s0));
        vst1q_u8(out + 16u, veorq_u8(vld1q_u8(in + 16u), s1));
        vst1q_u8(out + 32u, veorq_u8(vld1q_u8(in + 32u), s2));
        vst1q_u8(out + 48u, veorq_u8(vld1q_u8(in + 48u), s3));

        in += 64u;
        out += 64u;
        len -= 64u;
    }

    while (len >= 16u) {
        const uint8x16_t ks = arm64_aes_encrypt_one(ctx, make_ctr_block(nonce_vec, counter++));
        vst1q_u8(out, veorq_u8(vld1q_u8(in), ks));
        in += 16u;
        out += 16u;
        len -= 16u;
    }

    if (len > 0u) {
        uint8_t ks_bytes[16];
        vst1q_u8(ks_bytes, arm64_aes_encrypt_one(ctx, make_ctr_block(nonce_vec, counter)));
        for (size_t i = 0u; i < len; i++) {
            out[i] = (uint8_t)(in[i] ^ ks_bytes[i]);
        }
        aemi_aead_wipe(ks_bytes, sizeof(ks_bytes));
    }
}

/// Loads 16 big-endian bytes into NEON vector [lane 0 = bytes 8..15 BE, lane 1 = bytes 0..7 BE]
/// in 2 vector instructions (`rev64` + `ext`), zero GPR crossing.
AEMI_ARM64_AES_ATTR
static inline poly64x2_t load_be_p64x2(const uint8_t *p) {
    const uint8x16_t rev = vrev64q_u8(vld1q_u8(p));
    return vreinterpretq_p64_u8(vextq_u8(rev, rev, 8));
}

AEMI_ARM64_AES_ATTR
static inline poly64x2_t load_h_vec(uint64_t lo, uint64_t hi) {
    return vreinterpretq_p64_u64(vcombine_u64(vcreate_u64(lo), vcreate_u64(hi)));
}

AEMI_ARM64_AES_ATTR
static inline void karatsuba_acc_vec(
    poly64x2_t x, poly64x2_t h, uint64x2_t *acc_lo, uint64x2_t *acc_hi, uint64x2_t *acc_mid
) {
    const poly64x1_t x_lo = vget_low_p64(x);
    const poly64x1_t h_lo = vget_low_p64(h);
    const uint64x1_t x_xor = veor_u64(vreinterpret_u64_p64(x_lo), vreinterpret_u64_p64(vget_high_p64(x)));
    const uint64x1_t h_xor = veor_u64(vreinterpret_u64_p64(h_lo), vreinterpret_u64_p64(vget_high_p64(h)));

    *acc_lo = veorq_u64(*acc_lo, vreinterpretq_u64_p128(vmull_p64(vget_lane_p64(x_lo, 0), vget_lane_p64(h_lo, 0))));
    *acc_hi = veorq_u64(*acc_hi, vreinterpretq_u64_p128(vmull_high_p64(x, h)));
    *acc_mid = veorq_u64(
        *acc_mid,
        vreinterpretq_u64_p128(vmull_p64(
            vget_lane_p64(vreinterpret_p64_u64(x_xor), 0),
            vget_lane_p64(vreinterpret_p64_u64(h_xor), 0)
        ))
    );
}

/// Pure-NEON 2-PMULL reduction modulo reflected GHASH polynomial `t^128 + (0xc2 << 120) + 1`.
AEMI_ARM64_AES_ATTR
static inline poly64x2_t finish_karatsuba_reduce_vec(uint64x2_t lo, uint64x2_t hi, uint64x2_t mid_sum) {
    const uint64x2_t mid = veorq_u64(mid_sum, veorq_u64(lo, hi));
    const uint64x2_t zero = vdupq_n_u64(0u);
    lo = veorq_u64(lo, vextq_u64(zero, mid, 1));
    hi = veorq_u64(hi, vextq_u64(mid, zero, 1));

    const poly64_t poly = (poly64_t)0xc200000000000000ULL;
    const uint64x2_t t1 = vreinterpretq_u64_p128(vmull_p64(vget_lane_p64(vreinterpret_p64_u64(vget_low_u64(lo)), 0), poly));
    const uint64x2_t lo_swapped = vextq_u64(lo, lo, 1);
    const uint64x2_t lo_red = veorq_u64(lo_swapped, t1);  // lane 0 = lo1, lane 1 = lo0 ^ t1.hi
    const uint64x2_t t2 = vreinterpretq_u64_p128(vmull_p64(vget_lane_p64(vreinterpret_p64_u64(vget_low_u64(lo_red)), 0), poly));
    const uint64x2_t lo_red_swapped = vextq_u64(lo_red, lo_red, 1);
    return vreinterpretq_p64_u64(veorq_u64(hi, veorq_u64(lo_red_swapped, t2)));
}

AEMI_ARM64_AES_ATTR
void aemi_ghash_update_arm64(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
) {
    poly64x2_t y = load_h_vec(*y_lo, *y_hi);
    const poly64x2_t h1 = load_h_vec(ctx->h_ref_lo[0], ctx->h_ref_hi[0]);
    const poly64x2_t h2 = load_h_vec(ctx->h_ref_lo[1], ctx->h_ref_hi[1]);
    const poly64x2_t h3 = load_h_vec(ctx->h_ref_lo[2], ctx->h_ref_hi[2]);
    const poly64x2_t h4 = load_h_vec(ctx->h_ref_lo[3], ctx->h_ref_hi[3]);

    while (len >= 64u) {
        const poly64x2_t x0 = vreinterpretq_p64_u64(
            veorq_u64(vreinterpretq_u64_p64(y), vreinterpretq_u64_p64(load_be_p64x2(data + 0u)))
        );
        const poly64x2_t x1 = load_be_p64x2(data + 16u);
        const poly64x2_t x2 = load_be_p64x2(data + 32u);
        const poly64x2_t x3 = load_be_p64x2(data + 48u);

        uint64x2_t lo = vdupq_n_u64(0u), hi = vdupq_n_u64(0u), mid = vdupq_n_u64(0u);
        karatsuba_acc_vec(x0, h4, &lo, &hi, &mid);
        karatsuba_acc_vec(x1, h3, &lo, &hi, &mid);
        karatsuba_acc_vec(x2, h2, &lo, &hi, &mid);
        karatsuba_acc_vec(x3, h1, &lo, &hi, &mid);
        y = finish_karatsuba_reduce_vec(lo, hi, mid);

        data += 64u;
        len -= 64u;
    }

    while (len >= 16u) {
        const poly64x2_t x = vreinterpretq_p64_u64(
            veorq_u64(vreinterpretq_u64_p64(y), vreinterpretq_u64_p64(load_be_p64x2(data)))
        );
        uint64x2_t lo = vdupq_n_u64(0u), hi = vdupq_n_u64(0u), mid = vdupq_n_u64(0u);
        karatsuba_acc_vec(x, h1, &lo, &hi, &mid);
        y = finish_karatsuba_reduce_vec(lo, hi, mid);
        data += 16u;
        len -= 16u;
    }

    if (len > 0u) {
        uint8_t tail[16];
        memset(tail, 0, sizeof(tail));
        memcpy(tail, data, len);
        const poly64x2_t x = vreinterpretq_p64_u64(
            veorq_u64(vreinterpretq_u64_p64(y), vreinterpretq_u64_p64(load_be_p64x2(tail)))
        );
        uint64x2_t lo = vdupq_n_u64(0u), hi = vdupq_n_u64(0u), mid = vdupq_n_u64(0u);
        karatsuba_acc_vec(x, h1, &lo, &hi, &mid);
        y = finish_karatsuba_reduce_vec(lo, hi, mid);
        aemi_aead_wipe(tail, sizeof(tail));
    }

    const uint64x2_t y_u64 = vreinterpretq_u64_p64(y);
    *y_lo = vgetq_lane_u64(y_u64, 0);
    *y_hi = vgetq_lane_u64(y_u64, 1);
}

#else
typedef int aemi_aes_arm64_unused_t;
#endif
