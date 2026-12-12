//
//  aemi_keccak_neon.c
//  CAemiMLKEM
//
//  ARM64 NEON + FEAT_SHA3 2-way parallel Keccak-f[1600] using hardware `eor3`, `rax1`, `xar`, and
//  `bcax` instructions (Apple Silicon and ARMv8.2-SHA3 Linux servers).
//

#include "aemi_mlkem_internal.h"

#if defined(__aarch64__)

#include <arm_neon.h>

static const uint64_t keccak_rc_neon[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL, 0x800000000000808aULL, 0x8000000080008000ULL,
    0x000000000000808bULL, 0x0000000080000001ULL, 0x8000000080008081ULL, 0x8000000000008009ULL,
    0x000000000000008aULL, 0x0000000000000088ULL, 0x0000000080008009ULL, 0x000000008000000aULL,
    0x000000008000808bULL, 0x800000000000008bULL, 0x8000000000008089ULL, 0x8000000000008003ULL,
    0x8000000000008002ULL, 0x8000000000000080ULL, 0x000000000000800aULL, 0x800000008000000aULL,
    0x8000000080008081ULL, 0x8000000000008080ULL, 0x0000000080000001ULL, 0x8000000080008008ULL
};

#if !defined(__ARM_FEATURE_SHA3) && defined(__clang__)
__attribute__((target("sha3")))
#elif !defined(__ARM_FEATURE_SHA3)
__attribute__((target("+sha3")))
#endif
void aemi_keccak_f1600_x2_neon_sha3(uint64_t s0[25], uint64_t s1[25]) {
    uint64x2_t a[25];
    for (size_t i = 0; i < 25u; i++) {
        a[i] = vcombine_u64(vcreate_u64(s0[i]), vcreate_u64(s1[i]));
    }

    // `vxarq_u64(x, y, imm)` computes ROR(x ^ y, imm), so ROL(x ^ y, r) == vxarq_u64(x, y, 64 - r).
    // `vbcaxq_u64(a, b, c)` computes a ^ (b & ~c) == a ^ ((~c) & b).
    for (size_t round = 0; round < 24u; round++) {
        uint64x2_t c0 = veor3q_u64(a[0], a[5], veor3q_u64(a[10], a[15], a[20]));
        uint64x2_t c1 = veor3q_u64(a[1], a[6], veor3q_u64(a[11], a[16], a[21]));
        uint64x2_t c2 = veor3q_u64(a[2], a[7], veor3q_u64(a[12], a[17], a[22]));
        uint64x2_t c3 = veor3q_u64(a[3], a[8], veor3q_u64(a[13], a[18], a[23]));
        uint64x2_t c4 = veor3q_u64(a[4], a[9], veor3q_u64(a[14], a[19], a[24]));

        uint64x2_t d0 = vrax1q_u64(c4, c1);
        uint64x2_t d1 = vrax1q_u64(c0, c2);
        uint64x2_t d2 = vrax1q_u64(c1, c3);
        uint64x2_t d3 = vrax1q_u64(c2, c4);
        uint64x2_t d4 = vrax1q_u64(c3, c0);

        uint64x2_t b[25];
        b[0]  = veorq_u64(a[0], d0);
        b[1]  = vxarq_u64(a[6], d1, 20);   // ROL 44
        b[2]  = vxarq_u64(a[12], d2, 21);  // ROL 43
        b[3]  = vxarq_u64(a[18], d3, 43);  // ROL 21
        b[4]  = vxarq_u64(a[24], d4, 50);  // ROL 14

        b[5]  = vxarq_u64(a[3], d3, 36);   // ROL 28
        b[6]  = vxarq_u64(a[9], d4, 44);   // ROL 20
        b[7]  = vxarq_u64(a[10], d0, 61);  // ROL 3
        b[8]  = vxarq_u64(a[16], d1, 19);  // ROL 45
        b[9]  = vxarq_u64(a[22], d2, 3);   // ROL 61

        b[10] = vxarq_u64(a[1], d1, 63);   // ROL 1
        b[11] = vxarq_u64(a[7], d2, 58);   // ROL 6
        b[12] = vxarq_u64(a[13], d3, 39);  // ROL 25
        b[13] = vxarq_u64(a[19], d4, 56);  // ROL 8
        b[14] = vxarq_u64(a[20], d0, 46);  // ROL 18

        b[15] = vxarq_u64(a[4], d4, 37);   // ROL 27
        b[16] = vxarq_u64(a[5], d0, 28);   // ROL 36
        b[17] = vxarq_u64(a[11], d1, 54);  // ROL 10
        b[18] = vxarq_u64(a[17], d2, 49);  // ROL 15
        b[19] = vxarq_u64(a[23], d3, 8);   // ROL 56

        b[20] = vxarq_u64(a[2], d2, 2);    // ROL 62
        b[21] = vxarq_u64(a[8], d3, 9);    // ROL 55
        b[22] = vxarq_u64(a[14], d4, 25);  // ROL 39
        b[23] = vxarq_u64(a[15], d0, 23);  // ROL 41
        b[24] = vxarq_u64(a[21], d1, 62);  // ROL 2

        for (size_t row = 0; row < 25u; row += 5u) {
            a[row + 0u] = vbcaxq_u64(b[row + 0u], b[row + 2u], b[row + 1u]);
            a[row + 1u] = vbcaxq_u64(b[row + 1u], b[row + 3u], b[row + 2u]);
            a[row + 2u] = vbcaxq_u64(b[row + 2u], b[row + 4u], b[row + 3u]);
            a[row + 3u] = vbcaxq_u64(b[row + 3u], b[row + 0u], b[row + 4u]);
            a[row + 4u] = vbcaxq_u64(b[row + 4u], b[row + 1u], b[row + 0u]);
        }
        a[0] = veorq_u64(a[0], vdupq_n_u64(keccak_rc_neon[round]));
    }

    for (size_t i = 0; i < 25u; i++) {
        s0[i] = vgetq_lane_u64(a[i], 0);
        s1[i] = vgetq_lane_u64(a[i], 1);
    }
}

#else
typedef int aemi_keccak_neon_unused_t;
#endif
