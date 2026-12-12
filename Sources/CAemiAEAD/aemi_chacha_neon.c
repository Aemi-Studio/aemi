//
//  aemi_chacha_neon.c
//  CAemiAEAD
//
//  ARM64 NEON 4-block parallel RFC 8439 ChaCha20 (256 bytes per 20-round iteration).
//

#include "aemi_aead_internal.h"

#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN

#include <arm_neon.h>

static inline uint32x4_t neon_rotl32(uint32x4_t x, int n) {
    switch (n) {
    case 16: return vreinterpretq_u32_u16(vrev32q_u16(vreinterpretq_u16_u32(x)));
    case 12: return vsliq_n_u32(vshrq_n_u32(x, 20), x, 12);
    case 8:  return vsliq_n_u32(vshrq_n_u32(x, 24), x, 8);
    default: return vsliq_n_u32(vshrq_n_u32(x, 25), x, 7);
    }
}

#define NEON_QR(a, b, c, d)                                       \
    do {                                                          \
        a = vaddq_u32(a, b); d = veorq_u32(d, a); d = neon_rotl32(d, 16); \
        c = vaddq_u32(c, d); b = veorq_u32(b, c); b = neon_rotl32(b, 12); \
        a = vaddq_u32(a, b); d = veorq_u32(d, a); d = neon_rotl32(d, 8);  \
        c = vaddq_u32(c, d); b = veorq_u32(b, c); b = neon_rotl32(b, 7);  \
    } while (0)

static inline void transpose_xor_4x4(
    uint8_t *out, const uint8_t *in, size_t offset,
    uint32x4_t v0, uint32x4_t v1, uint32x4_t v2, uint32x4_t v3
) {
    const uint32x4_t t0 = vzip1q_u32(v0, v1);
    const uint32x4_t t1 = vzip2q_u32(v0, v1);
    const uint32x4_t t2 = vzip1q_u32(v2, v3);
    const uint32x4_t t3 = vzip2q_u32(v2, v3);

    const uint8x16_t b0 = vreinterpretq_u8_u64(vzip1q_u64(vreinterpretq_u64_u32(t0), vreinterpretq_u64_u32(t2)));
    const uint8x16_t b1 = vreinterpretq_u8_u64(vzip2q_u64(vreinterpretq_u64_u32(t0), vreinterpretq_u64_u32(t2)));
    const uint8x16_t b2 = vreinterpretq_u8_u64(vzip1q_u64(vreinterpretq_u64_u32(t1), vreinterpretq_u64_u32(t3)));
    const uint8x16_t b3 = vreinterpretq_u8_u64(vzip2q_u64(vreinterpretq_u64_u32(t1), vreinterpretq_u64_u32(t3)));

    vst1q_u8(out + 0u + offset, veorq_u8(vld1q_u8(in + 0u + offset), b0));
    vst1q_u8(out + 64u + offset, veorq_u8(vld1q_u8(in + 64u + offset), b1));
    vst1q_u8(out + 128u + offset, veorq_u8(vld1q_u8(in + 128u + offset), b2));
    vst1q_u8(out + 192u + offset, veorq_u8(vld1q_u8(in + 192u + offset), b3));
}

void aemi_chacha20_xor_neon(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    const uint32x4_t s0 = vdupq_n_u32(0x61707865u);
    const uint32x4_t s1 = vdupq_n_u32(0x3320646eu);
    const uint32x4_t s2 = vdupq_n_u32(0x79622d32u);
    const uint32x4_t s3 = vdupq_n_u32(0x6b206574u);
    const uint32x4_t s4 = vdupq_n_u32(aead_load32_le(key + 0u));
    const uint32x4_t s5 = vdupq_n_u32(aead_load32_le(key + 4u));
    const uint32x4_t s6 = vdupq_n_u32(aead_load32_le(key + 8u));
    const uint32x4_t s7 = vdupq_n_u32(aead_load32_le(key + 12u));
    const uint32x4_t s8 = vdupq_n_u32(aead_load32_le(key + 16u));
    const uint32x4_t s9 = vdupq_n_u32(aead_load32_le(key + 20u));
    const uint32x4_t s10 = vdupq_n_u32(aead_load32_le(key + 24u));
    const uint32x4_t s11 = vdupq_n_u32(aead_load32_le(key + 28u));
    const uint32x4_t s13 = vdupq_n_u32(aead_load32_le(nonce + 0u));
    const uint32x4_t s14 = vdupq_n_u32(aead_load32_le(nonce + 4u));
    const uint32x4_t s15 = vdupq_n_u32(aead_load32_le(nonce + 8u));
    const uint32_t step_arr[4] = {0u, 1u, 2u, 3u};
    const uint32x4_t step = vld1q_u32(step_arr);

    while (len >= 256u) {
        const uint32x4_t s12 = vaddq_u32(vdupq_n_u32(counter), step);
        uint32x4_t x0 = s0, x1 = s1, x2 = s2, x3 = s3;
        uint32x4_t x4 = s4, x5 = s5, x6 = s6, x7 = s7;
        uint32x4_t x8 = s8, x9 = s9, x10 = s10, x11 = s11;
        uint32x4_t x12 = s12, x13 = s13, x14 = s14, x15 = s15;

        for (int r = 0; r < 10; r++) {
            NEON_QR(x0, x4, x8, x12);
            NEON_QR(x1, x5, x9, x13);
            NEON_QR(x2, x6, x10, x14);
            NEON_QR(x3, x7, x11, x15);
            NEON_QR(x0, x5, x10, x15);
            NEON_QR(x1, x6, x11, x12);
            NEON_QR(x2, x7, x8, x13);
            NEON_QR(x3, x4, x9, x14);
        }

        transpose_xor_4x4(out, in, 0u, vaddq_u32(x0, s0), vaddq_u32(x1, s1), vaddq_u32(x2, s2), vaddq_u32(x3, s3));
        transpose_xor_4x4(out, in, 16u, vaddq_u32(x4, s4), vaddq_u32(x5, s5), vaddq_u32(x6, s6), vaddq_u32(x7, s7));
        transpose_xor_4x4(out, in, 32u, vaddq_u32(x8, s8), vaddq_u32(x9, s9), vaddq_u32(x10, s10), vaddq_u32(x11, s11));
        transpose_xor_4x4(out, in, 48u, vaddq_u32(x12, s12), vaddq_u32(x13, s13), vaddq_u32(x14, s14), vaddq_u32(x15, s15));

        counter += 4u;
        in += 256u;
        out += 256u;
        len -= 256u;
    }

    if (len > 0u) {
        aemi_chacha20_xor_scalar(key, nonce, counter, in, out, len);
    }
}

#else
typedef int aemi_chacha_neon_unused_t;
#endif
