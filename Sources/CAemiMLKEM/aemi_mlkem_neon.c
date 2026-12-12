//
//  aemi_mlkem_neon.c
//  CAemiMLKEM
//
//  ARM64 NEON 8-lane vectorized ML-KEM NTT, InvNTT, basemul, Barrett reduction, and Montgomery
//  conversion. Bit-for-bit identical to `aemi_mlkem_scalar.c`.
//

#include "aemi_mlkem_internal.h"

#if defined(__aarch64__)

#include <arm_neon.h>

static inline int16x8_t neon_mul_lo_s16(int16x8_t a, int16x8_t b) {
    // Modular low-16-bit lane multiplication via uint16x8_t: compiles to the identical
    // `mul.8h` instruction while avoiding signed-overflow UBSan traps in GCC's arm_neon.h.
    return vreinterpretq_s16_u16(vmulq_u16(vreinterpretq_u16_s16(a), vreinterpretq_u16_s16(b)));
}

static inline int16x8_t neon_fqmul(int16x8_t a, int16x8_t b) {
    const int16x8_t vq = vdupq_n_s16((int16_t)AEMI_MLKEM_Q);
    const int16x8_t vqinv = vdupq_n_s16((int16_t)AEMI_MLKEM_QINV);
    const int16x8_t lo = neon_mul_lo_s16(a, b);
    const int16x8_t t = neon_mul_lo_s16(lo, vqinv);
    const int16x8_t hi_ab = vqdmulhq_s16(a, b);
    const int16x8_t hi_tq = vqdmulhq_s16(t, vq);
    return vhsubq_s16(hi_ab, hi_tq);
}

static inline int16x8_t neon_barrett_reduce(int16x8_t a) {
    const int16x8_t vv = vdupq_n_s16(20159);
    const uint16x8_t vq = vdupq_n_u16((uint16_t)AEMI_MLKEM_Q);
    const int16x8_t t = vrshrq_n_s16(vqdmulhq_s16(a, vv), 11);
    return vreinterpretq_s16_u16(vmlsq_u16(vreinterpretq_u16_s16(a), vreinterpretq_u16_s16(t), vq));
}

void aemi_mlkem_ntt_neon(int16_t r[256]) {
    size_t k = 1u;

    // Layers len = 128, 64, 32, 16, 8: direct 8-lane butterflies.
    for (size_t len = 128u; len >= 8u; len >>= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16x8_t vzeta = vdupq_n_s16(aemi_mlkem_zetas[k++]);
            for (size_t j = start; j < start + len; j += 8u) {
                const int16x8_t a = vld1q_s16(&r[j]);
                const int16x8_t b = vld1q_s16(&r[j + len]);
                const int16x8_t t = neon_fqmul(vzeta, b);
                vst1q_s16(&r[j], vaddq_s16(a, t));
                vst1q_s16(&r[j + len], vsubq_s16(a, t));
            }
        }
    }

    // Layer len = 4: pack two adjacent 8-element blocks into low/high halves.
    for (size_t start = 0u; start < 256u; start += 16u) {
        const int16x4_t z0 = vdup_n_s16(aemi_mlkem_zetas[k++]);
        const int16x4_t z1 = vdup_n_s16(aemi_mlkem_zetas[k++]);
        const int16x8_t vzeta = vcombine_s16(z0, z1);
        const int16x8_t v0 = vld1q_s16(&r[start]);
        const int16x8_t v1 = vld1q_s16(&r[start + 8u]);
        const int16x8_t lo = vcombine_s16(vget_low_s16(v0), vget_low_s16(v1));
        const int16x8_t hi = vcombine_s16(vget_high_s16(v0), vget_high_s16(v1));
        const int16x8_t t = neon_fqmul(vzeta, hi);
        const int16x8_t nlo = vaddq_s16(lo, t);
        const int16x8_t nhi = vsubq_s16(lo, t);
        vst1q_s16(&r[start], vcombine_s16(vget_low_s16(nlo), vget_low_s16(nhi)));
        vst1q_s16(&r[start + 8u], vcombine_s16(vget_high_s16(nlo), vget_high_s16(nhi)));
    }

    // Layer len = 2: de-interleave 32-bit pairs (2x int16) with vuzp1q_u32 / vuzp2q_u32.
    for (size_t start = 0u; start < 256u; start += 16u) {
        const int16_t zarr[8] = {
            aemi_mlkem_zetas[k + 0u], aemi_mlkem_zetas[k + 0u],
            aemi_mlkem_zetas[k + 1u], aemi_mlkem_zetas[k + 1u],
            aemi_mlkem_zetas[k + 2u], aemi_mlkem_zetas[k + 2u],
            aemi_mlkem_zetas[k + 3u], aemi_mlkem_zetas[k + 3u]
        };
        k += 4u;
        const int16x8_t vzeta = vld1q_s16(zarr);
        const uint32x4_t u0 = vreinterpretq_u32_s16(vld1q_s16(&r[start]));
        const uint32x4_t u1 = vreinterpretq_u32_s16(vld1q_s16(&r[start + 8u]));
        const int16x8_t ev = vreinterpretq_s16_u32(vuzp1q_u32(u0, u1));
        const int16x8_t od = vreinterpretq_s16_u32(vuzp2q_u32(u0, u1));
        const int16x8_t t = neon_fqmul(vzeta, od);
        const uint32x4_t nev = vreinterpretq_u32_s16(vaddq_s16(ev, t));
        const uint32x4_t nod = vreinterpretq_u32_s16(vsubq_s16(ev, t));
        vst1q_s16(&r[start], vreinterpretq_s16_u32(vzip1q_u32(nev, nod)));
        vst1q_s16(&r[start + 8u], vreinterpretq_s16_u32(vzip2q_u32(nev, nod)));
    }
}

void aemi_mlkem_invntt_neon(int16_t r[256]) {
    size_t k = 127u;

    // Layer len = 2
    for (size_t start = 0u; start < 256u; start += 16u) {
        const int16_t zarr[8] = {
            aemi_mlkem_zetas[k - 0u], aemi_mlkem_zetas[k - 0u],
            aemi_mlkem_zetas[k - 1u], aemi_mlkem_zetas[k - 1u],
            aemi_mlkem_zetas[k - 2u], aemi_mlkem_zetas[k - 2u],
            aemi_mlkem_zetas[k - 3u], aemi_mlkem_zetas[k - 3u]
        };
        k -= 4u;
        const int16x8_t vzeta = vld1q_s16(zarr);
        const uint32x4_t u0 = vreinterpretq_u32_s16(vld1q_s16(&r[start]));
        const uint32x4_t u1 = vreinterpretq_u32_s16(vld1q_s16(&r[start + 8u]));
        const int16x8_t ev = vreinterpretq_s16_u32(vuzp1q_u32(u0, u1));
        const int16x8_t od = vreinterpretq_s16_u32(vuzp2q_u32(u0, u1));
        const uint32x4_t nev = vreinterpretq_u32_s16(neon_barrett_reduce(vaddq_s16(ev, od)));
        const uint32x4_t nod = vreinterpretq_u32_s16(neon_fqmul(vzeta, vsubq_s16(od, ev)));
        vst1q_s16(&r[start], vreinterpretq_s16_u32(vzip1q_u32(nev, nod)));
        vst1q_s16(&r[start + 8u], vreinterpretq_s16_u32(vzip2q_u32(nev, nod)));
    }

    // Layer len = 4
    for (size_t start = 0u; start < 256u; start += 16u) {
        const int16x4_t z0 = vdup_n_s16(aemi_mlkem_zetas[k--]);
        const int16x4_t z1 = vdup_n_s16(aemi_mlkem_zetas[k--]);
        const int16x8_t vzeta = vcombine_s16(z0, z1);
        const int16x8_t v0 = vld1q_s16(&r[start]);
        const int16x8_t v1 = vld1q_s16(&r[start + 8u]);
        const int16x8_t lo = vcombine_s16(vget_low_s16(v0), vget_low_s16(v1));
        const int16x8_t hi = vcombine_s16(vget_high_s16(v0), vget_high_s16(v1));
        const int16x8_t nlo = neon_barrett_reduce(vaddq_s16(lo, hi));
        const int16x8_t nhi = neon_fqmul(vzeta, vsubq_s16(hi, lo));
        vst1q_s16(&r[start], vcombine_s16(vget_low_s16(nlo), vget_low_s16(nhi)));
        vst1q_s16(&r[start + 8u], vcombine_s16(vget_high_s16(nlo), vget_high_s16(nhi)));
    }

    // Layers len = 8, 16, 32, 64, 128
    for (size_t len = 8u; len <= 128u; len <<= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16x8_t vzeta = vdupq_n_s16(aemi_mlkem_zetas[k--]);
            for (size_t j = start; j < start + len; j += 8u) {
                const int16x8_t a = vld1q_s16(&r[j]);
                const int16x8_t b = vld1q_s16(&r[j + len]);
                vst1q_s16(&r[j], neon_barrett_reduce(vaddq_s16(a, b)));
                vst1q_s16(&r[j + len], neon_fqmul(vzeta, vsubq_s16(b, a)));
            }
        }
    }

    const int16x8_t vf = vdupq_n_s16((int16_t)AEMI_MLKEM_INVNTT_F);
    for (size_t j = 0u; j < 256u; j += 8u) {
        vst1q_s16(&r[j], neon_fqmul(vld1q_s16(&r[j]), vf));
    }
}

void aemi_mlkem_basemul_acc_neon(
    int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate
) {
    for (size_t i = 0u; i < 64u; i += 4u) {
        const int16_t z0 = aemi_mlkem_zetas[64u + i + 0u];
        const int16_t z1 = aemi_mlkem_zetas[64u + i + 1u];
        const int16_t z2 = aemi_mlkem_zetas[64u + i + 2u];
        const int16_t z3 = aemi_mlkem_zetas[64u + i + 3u];
        const int16_t zarr[8] = {z0, (int16_t)(-z0), z1, (int16_t)(-z1), z2, (int16_t)(-z2), z3, (int16_t)(-z3)};
        const int16x8_t vzeta = vld1q_s16(zarr);

        const size_t base = 4u * i;
        const int16x8_t va0 = vld1q_s16(&a[base]);
        const int16x8_t va1 = vld1q_s16(&a[base + 8u]);
        const int16x8_t vb0 = vld1q_s16(&b[base]);
        const int16x8_t vb1 = vld1q_s16(&b[base + 8u]);

        const int16x8_t a_ev = vuzp1q_s16(va0, va1);
        const int16x8_t a_od = vuzp2q_s16(va0, va1);
        const int16x8_t b_ev = vuzp1q_s16(vb0, vb1);
        const int16x8_t b_od = vuzp2q_s16(vb0, vb1);

        const int16x8_t r_ev = vaddq_s16(neon_fqmul(neon_fqmul(a_od, b_od), vzeta), neon_fqmul(a_ev, b_ev));
        const int16x8_t r_od = vaddq_s16(neon_fqmul(a_ev, b_od), neon_fqmul(a_od, b_ev));

        const int16x8_t p0 = vzip1q_s16(r_ev, r_od);
        const int16x8_t p1 = vzip2q_s16(r_ev, r_od);

        if (accumulate) {
            vst1q_s16(&out[base], vaddq_s16(vld1q_s16(&out[base]), p0));
            vst1q_s16(&out[base + 8u], vaddq_s16(vld1q_s16(&out[base + 8u]), p1));
        } else {
            vst1q_s16(&out[base], p0);
            vst1q_s16(&out[base + 8u], p1);
        }
    }
}

void aemi_mlkem_poly_reduce_neon(int16_t r[256]) {
    for (size_t i = 0u; i < 256u; i += 8u) {
        vst1q_s16(&r[i], neon_barrett_reduce(vld1q_s16(&r[i])));
    }
}

void aemi_mlkem_poly_tomont_neon(int16_t r[256]) {
    const int16x8_t vr2 = vdupq_n_s16((int16_t)AEMI_MLKEM_MONT_R2);
    for (size_t i = 0u; i < 256u; i += 8u) {
        vst1q_s16(&r[i], neon_fqmul(vld1q_s16(&r[i]), vr2));
    }
}

#else
typedef int aemi_mlkem_neon_unused_t;
#endif
