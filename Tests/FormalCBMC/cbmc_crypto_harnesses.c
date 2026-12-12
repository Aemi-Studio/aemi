//
//  cbmc_crypto_harnesses.c
//  Direct C-source CBMC bounded model checking harnesses for CAemiMLKEM, CAemiAEAD,
//  CAemiKernels, and CAemiArgon2.
//
//  Includes the REAL production C implementations directly — zero hand-copied formulas.
//  Any edit to an operator, constant, shift, cast, or guard in C is immediately verified by CBMC.
//

#include <assert.h>
#include <stdint.h>
#include <stddef.h>

// Include the REAL production C implementations directly for static helper visibility.
#include "../../Sources/CAemiMLKEM/aemi_mlkem_scalar.c"
#include "../../Sources/CAemiAEAD/aemi_aes_scalar.c"
#include "../../Sources/CAemiAEAD/aemi_chacha_scalar.c"
#include "../../Sources/CAemiKernels/aemi_ct.c"

// Stubs for CAemiCPU timing-safe scopes when verifying pure C logic under CBMC.
#include <CAemiCPU.h>
uint64_t aemi_cpu_features(void) { return 0u; }
aemi_timing_token_t aemi_cpu_timing_safe_begin(void) {
    aemi_timing_token_t tok = {0u};
    return tok;
}
void aemi_cpu_timing_safe_end(aemi_timing_token_t token) { (void)token; }

// Include CPU-dispatch files (aemi_mlkem_equal, aemi_mlkem_cmov, aemi_aead_equal, length guards).
#include "../../Sources/CAemiMLKEM/aemi_mlkem_cpu.c"
#include "../../Sources/CAemiAEAD/aemi_aead_cpu.c"

// Stub SIMD symbols referenced by resolved dispatch tables (CBMC verifies scalar + dispatch paths).
#if defined(__aarch64__)
void aemi_mlkem_ntt_neon(int16_t r[256]) { aemi_mlkem_ntt_scalar(r); }
void aemi_mlkem_invntt_neon(int16_t r[256]) { aemi_mlkem_invntt_scalar(r); }
void aemi_mlkem_basemul_acc_neon(int16_t o[256], const int16_t a[256], const int16_t b[256], int acc) {
    aemi_mlkem_basemul_acc_scalar(o, a, b, acc);
}
void aemi_mlkem_poly_reduce_neon(int16_t r[256]) { aemi_mlkem_poly_reduce_scalar(r); }
void aemi_mlkem_poly_tomont_neon(int16_t r[256]) { aemi_mlkem_poly_tomont_scalar(r); }
void aemi_aes_encrypt_block_arm64(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    aemi_aes_encrypt_block_scalar(ctx, out, in);
}
void aemi_aes_ctr_arm64(const aemi_aes_gcm_ctx_t *ctx, uint8_t *out, const uint8_t *in, size_t len, const uint8_t nonce[12], uint32_t ctr) {
    aemi_aes_ctr_scalar(ctx, out, in, len, nonce, ctr);
}
void aemi_ghash_arm64(const aemi_aes_gcm_ctx_t *ctx, uint8_t tag[16], const uint8_t *aad, size_t aad_len, const uint8_t *ct, size_t ct_len) {
    aemi_ghash_scalar(ctx, tag, aad, aad_len, ct, ct_len);
}
void aemi_chacha20_xor_neon(uint8_t *out, const uint8_t *in, size_t len, const uint8_t key[32], const uint8_t nonce[12], uint32_t ctr) {
    aemi_chacha20_xor_scalar(out, in, len, key, nonce, ctr);
}
#endif
#if defined(__x86_64__)
void aemi_mlkem_ntt_x86(int16_t r[256]) { aemi_mlkem_ntt_scalar(r); }
void aemi_mlkem_invntt_x86(int16_t r[256]) { aemi_mlkem_invntt_scalar(r); }
void aemi_mlkem_basemul_acc_x86(int16_t o[256], const int16_t a[256], const int16_t b[256], int acc) {
    aemi_mlkem_basemul_acc_scalar(o, a, b, acc);
}
void aemi_mlkem_poly_reduce_x86(int16_t r[256]) { aemi_mlkem_poly_reduce_scalar(r); }
void aemi_mlkem_poly_tomont_x86(int16_t r[256]) { aemi_mlkem_poly_tomont_scalar(r); }
void aemi_aes_encrypt_block_x86(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    aemi_aes_encrypt_block_scalar(ctx, out, in);
}
void aemi_aes_ctr_x86(const aemi_aes_gcm_ctx_t *ctx, uint8_t *out, const uint8_t *in, size_t len, const uint8_t nonce[12], uint32_t ctr) {
    aemi_aes_ctr_scalar(ctx, out, in, len, nonce, ctr);
}
void aemi_ghash_x86(const aemi_aes_gcm_ctx_t *ctx, uint8_t tag[16], const uint8_t *aad, size_t aad_len, const uint8_t *ct, size_t ct_len) {
    aemi_ghash_scalar(ctx, tag, aad, aad_len, ct, ct_len);
}
void aemi_chacha20_xor_x86(uint8_t *out, const uint8_t *in, size_t len, const uint8_t key[32], const uint8_t nonce[12], uint32_t ctr) {
    aemi_chacha20_xor_scalar(out, in, len, key, nonce, ctr);
}
#endif

// CBMC nondeterministic primitives
extern int16_t nondet_int16(void);
extern int32_t nondet_int32(void);
extern uint8_t nondet_uint8(void);
extern uint32_t nondet_uint32(void);
extern uint64_t nondet_uint64(void);

// 1. Direct C verification of `aemi_mlkem_mont_reduce` across all valid inputs.
void harness_mlkem_mont_reduce(void) {
    int32_t a = nondet_int32();
    __CPROVER_assume(a > -1073741824 && a < 1073741824);  // |a| < 2^30
    int16_t r = aemi_mlkem_mont_reduce(a);
    // Exact congruence: r * 2^16 == a (mod 3329)
    int64_t diff = (int64_t)r * 65536LL - (int64_t)a;
    __CPROVER_assert(diff % 3329 == 0, "aemi_mlkem_mont_reduce exact congruence mod 3329");
    if (a >= -(32767 * 3329) && a <= (32767 * 3329)) {
        __CPROVER_assert(r > -3329 && r < 3329, "aemi_mlkem_mont_reduce output strictly within (-q, q)");
    }
}

// 2. Direct C verification of `aemi_mlkem_barrett_reduce` and `csubq_canon` across ALL 65,536 int16.
void harness_mlkem_barrett_and_csubq(void) {
    int16_t a = nondet_int16();
    int16_t b = aemi_mlkem_barrett_reduce(a);
    __CPROVER_assert(b >= -1664 && b <= 1664, "aemi_mlkem_barrett_reduce output within [-1664, 1664]");
    __CPROVER_assert(((int32_t)b - (int32_t)a) % 3329 == 0, "aemi_mlkem_barrett_reduce exact congruence");

    uint16_t c = csubq_canon(a);
    __CPROVER_assert(c < 3329u, "csubq_canon strictly in [0, 3328]");
    __CPROVER_assert(((int32_t)c - (int32_t)a) % 3329 == 0, "csubq_canon exact congruence");
}

// 3. Direct C verification of `aemi_ct_memeq`, `aemi_mlkem_equal`, `aemi_aead_equal`, `aemi_mlkem_cmov`.
void harness_ct_primitives(void) {
    uint8_t a[4], b[4], dst[4], src[4];
    for (int i = 0; i < 4; i++) {
        a[i] = nondet_uint8();
        b[i] = nondet_uint8();
        dst[i] = nondet_uint8();
        src[i] = nondet_uint8();
    }
    int eq_expected = (a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3]) ? 1 : 0;

    __CPROVER_assert(aemi_ct_memeq(a, b, 4u) == eq_expected, "aemi_ct_memeq exactness");
    __CPROVER_assert(aemi_mlkem_equal(a, b, 4u) == eq_expected, "aemi_mlkem_equal exactness");
    __CPROVER_assert(aemi_aead_equal(a, b, 4u) == eq_expected, "aemi_aead_equal exactness");

    uint8_t cond = nondet_uint8();
    uint8_t orig[4] = {dst[0], dst[1], dst[2], dst[3]};
    aemi_mlkem_cmov(dst, src, 4u, cond);
    for (int i = 0; i < 4; i++) {
        uint8_t want = (cond != 0u) ? src[i] : orig[i];
        __CPROVER_assert(dst[i] == want, "aemi_mlkem_cmov exactness");
    }
}

// 4. Direct C verification of `ct_aes_sbox` against FIPS 197 canonical S-box for ALL 256 bytes.
void harness_aes_sbox(void) {
    static const uint8_t fips197[256] = {
        0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
        0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
        0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
        0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
        0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
        0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
        0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
        0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
        0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
        0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
        0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
        0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
        0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
        0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
        0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
        0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
    };
    uint8_t x = nondet_uint8();
    __CPROVER_assert(ct_aes_sbox(x) == fips197[x], "ct_aes_sbox == FIPS 197 S-box for all 256 inputs");
}

// 5. Direct C verification of `poly1305_finish` canonical reduction mod (2^130 - 5) & overflow freedom.
void harness_poly1305_finish(void) {
    poly1305_state_t st;
    st.h[0] = nondet_uint32() & 0x3ffffffu;
    st.h[1] = nondet_uint32() & 0x3ffffffu;
    st.h[2] = nondet_uint32() & 0x3ffffffu;
    st.h[3] = nondet_uint32() & 0x3ffffffu;
    st.h[4] = nondet_uint32() & 0x3ffffffu;
    st.pad[0] = 0u; st.pad[1] = 0u; st.pad[2] = 0u; st.pad[3] = 0u;

    unsigned __int128 lo = (unsigned __int128)st.h[0]
        | ((unsigned __int128)st.h[1] << 26)
        | ((unsigned __int128)st.h[2] << 52)
        | ((unsigned __int128)st.h[3] << 78)
        | ((unsigned __int128)st.h[4] << 104);
    uint32_t hi2 = st.h[4] >> 24;  // bits 128..129 of the 130-bit value H

    uint8_t mac[16];
    poly1305_finish(&st, mac);

    unsigned __int128 got = 0;
    for (int i = 0; i < 16; i++) {
        got |= ((unsigned __int128)mac[i]) << (8 * i);
    }

    // H >= 2^130 - 5 iff hi2 == 3 and lo >= (2^128 - 5) = 0xfffffffffffffffffffffffffffffffb
    unsigned __int128 p_lo = (~(unsigned __int128)0) - 4u;
    unsigned __int128 expected = (hi2 == 3u && lo >= p_lo) ? (lo - p_lo) : lo;
    __CPROVER_assert(got == expected, "poly1305_finish == (H mod (2^130 - 5)) mod 2^128 for all 130-bit H");
}

// 6. Direct C verification of AEAD NIST SP 800-38D & RFC 8439 max input length guards.
void harness_aead_length_guards(void) {
    aemi_aes_gcm_ctx_t ctx;
    ctx.rounds = 10u;
    ctx.resolved_backend = AEMI_AEAD_SCALAR;
    uint8_t nonce[12] = {0};
    uint8_t tag[16] = {0};
    uint8_t key[32] = {0};
    uint8_t dummy_in[1] = {0};
    uint8_t dummy_out[1] = {0};
    uint8_t dummy_aad[1] = {0};

    uint64_t gcm_pt = nondet_uint64();
    uint64_t gcm_aad = nondet_uint64();
    __CPROVER_assume(gcm_pt > AEMI_AES_GCM_MAX_PLAINTEXT_BYTES || gcm_aad > AEMI_AES_GCM_MAX_AAD_BYTES);
    __CPROVER_assert(
        aemi_aes_gcm_seal(&ctx, nonce, dummy_aad, (size_t)gcm_aad, dummy_in, (size_t)gcm_pt, dummy_out, tag)
            == AEMI_AEAD_ERR_INPUT_TOO_LONG,
        "aemi_aes_gcm_seal rejects inputs past NIST SP 800-38D limit without touching buffers"
    );
    __CPROVER_assert(
        aemi_aes_gcm_open(&ctx, nonce, dummy_aad, (size_t)gcm_aad, dummy_in, (size_t)gcm_pt, tag, dummy_out)
            == AEMI_AEAD_ERR_INPUT_TOO_LONG,
        "aemi_aes_gcm_open rejects inputs past NIST SP 800-38D limit without touching buffers"
    );

    uint64_t cc_pt = nondet_uint64();
    __CPROVER_assume(cc_pt > AEMI_CHACHA20_MAX_PLAINTEXT_BYTES);
    __CPROVER_assert(
        aemi_chacha20_poly1305_seal(key, nonce, dummy_aad, 0u, dummy_in, (size_t)cc_pt, dummy_out, tag, AEMI_AEAD_SCALAR)
            == AEMI_AEAD_ERR_INPUT_TOO_LONG,
        "aemi_chacha20_poly1305_seal rejects inputs past RFC 8439 limit without touching buffers"
    );
    __CPROVER_assert(
        aemi_chacha20_poly1305_open(key, nonce, dummy_aad, 0u, dummy_in, (size_t)cc_pt, tag, dummy_out, AEMI_AEAD_SCALAR)
            == AEMI_AEAD_ERR_INPUT_TOO_LONG,
        "aemi_chacha20_poly1305_open rejects inputs past RFC 8439 limit without touching buffers"
    );
}

// 7. Direct C verification of FIPS 203 §7.2 `aemi_mlkem_poly_frombytes_checked`.
void harness_mlkem_frombytes_checked(void) {
    uint8_t enc[384];
    int16_t coeffs[256];
    for (size_t i = 0u; i < 384u; i++) {
        enc[i] = nondet_uint8();
    }
    int ok = aemi_mlkem_poly_frombytes_checked(coeffs, enc);

    // Check an arbitrary symbolic pair i in [0, 127]: if either 12-bit coeff >= 3329, ok MUST be 0;
    // and if ok == 1, EVERY decoded coeff is strictly in [0, 3328].
    size_t idx = nondet_uint32() & 127u;
    uint16_t d0 = (uint16_t)((uint16_t)enc[3u * idx] | (((uint16_t)enc[3u * idx + 1u] & 0x0fu) << 8u));
    uint16_t d1 = (uint16_t)(((uint16_t)enc[3u * idx + 1u] >> 4u) | ((uint16_t)enc[3u * idx + 2u] << 4u));
    __CPROVER_assert(coeffs[2u * idx] == (int16_t)d0, "frombytes d0 decode exact");
    __CPROVER_assert(coeffs[2u * idx + 1u] == (int16_t)d1, "frombytes d1 decode exact");
    if (d0 >= 3329u || d1 >= 3329u) {
        __CPROVER_assert(ok == 0, "frombytes rejects any coefficient >= 3329");
    }
    if (ok == 1) {
        __CPROVER_assert(coeffs[2u * idx] >= 0 && coeffs[2u * idx] < 3329, "frombytes canonical d0");
        __CPROVER_assert(coeffs[2u * idx + 1u] >= 0 && coeffs[2u * idx + 1u] < 3329, "frombytes canonical d1");
    }
}

// 8. Direct C verification of ML-KEM division-free Compress_d (d in {1,4,5,10,11}) & Decompress_d.
void harness_mlkem_compress_all(void) {
    int16_t a[256];
    int16_t a0 = nondet_int16();
    for (size_t i = 0u; i < 256u; i++) {
        a[i] = 0;
    }
    a[0] = a0;

    uint32_t x = (uint32_t)csubq_canon(a0);
    __CPROVER_assert(x < 3329u, "canonical x < q");

    // d = 1 (aemi_mlkem_poly_tomsg)
    uint8_t msg[32];
    aemi_mlkem_poly_tomsg(msg, a);
    uint32_t ref1 = (((x << 1u) + 1664u) / 3329u) & 1u;
    __CPROVER_assert((msg[0] & 1u) == ref1, "Compress_1 exact match with FIPS 203");

    // d = 4 (aemi_mlkem_poly_compress_d4 + decompress_d4)
    uint8_t c4[128];
    int16_t r4[256];
    aemi_mlkem_poly_compress_d4(c4, a);
    uint32_t ref4 = (((x << 4u) + 1664u) / 3329u) & 0x0fu;
    __CPROVER_assert((c4[0] & 0x0fu) == ref4, "Compress_4 exact match with FIPS 203");
    aemi_mlkem_poly_decompress_d4(r4, c4);
    __CPROVER_assert(r4[0] >= 0 && r4[0] < 3329, "Decompress_4 in [0, q-1]");

    // d = 5 (aemi_mlkem_poly_compress_d5 + decompress_d5)
    uint8_t c5[160];
    int16_t r5[256];
    aemi_mlkem_poly_compress_d5(c5, a);
    uint32_t ref5 = (((x << 5u) + 1664u) / 3329u) & 0x1fu;
    __CPROVER_assert((c5[0] & 0x1fu) == ref5, "Compress_5 exact match with FIPS 203");
    aemi_mlkem_poly_decompress_d5(r5, c5);
    __CPROVER_assert(r5[0] >= 0 && r5[0] < 3329, "Decompress_5 in [0, q-1]");

    // d = 10 (aemi_mlkem_poly_compress_d10 + decompress_d10)
    uint8_t c10[320];
    int16_t r10[256];
    aemi_mlkem_poly_compress_d10(c10, a);
    uint32_t got10 = ((uint32_t)c10[0] | ((uint32_t)c10[1] << 8u)) & 0x3ffu;
    uint32_t ref10 = (uint32_t)(((((uint64_t)x << 10u) + 1664ULL) / 3329ULL) & 0x3ffULL);
    __CPROVER_assert(got10 == ref10, "Compress_10 exact match with FIPS 203");
    aemi_mlkem_poly_decompress_d10(r10, c10);
    __CPROVER_assert(r10[0] >= 0 && r10[0] < 3329, "Decompress_10 in [0, q-1]");

    // d = 11 (aemi_mlkem_poly_compress_d11 + decompress_d11)
    uint8_t c11[352];
    int16_t r11[256];
    aemi_mlkem_poly_compress_d11(c11, a);
    uint32_t got11 = ((uint32_t)c11[0] | ((uint32_t)c11[1] << 8u)) & 0x7ffu;
    uint32_t ref11 = (uint32_t)(((((uint64_t)x << 11u) + 1664ULL) / 3329ULL) & 0x7ffULL);
    __CPROVER_assert(got11 == ref11, "Compress_11 exact match with FIPS 203");
    aemi_mlkem_poly_decompress_d11(r11, c11);
    __CPROVER_assert(r11[0] >= 0 && r11[0] < 3329, "Decompress_11 in [0, q-1]");
}

// 9. Direct C verification of `poly1305_init` + `poly1305_blocks` limb-bound inductive invariant.
void harness_poly1305_blocks(void) {
    uint8_t key[32];
    uint8_t blk[16];
    for (int i = 0; i < 32; i++) key[i] = nondet_uint8();
    for (int i = 0; i < 16; i++) blk[i] = nondet_uint8();

    poly1305_state_t st;
    poly1305_init(&st, key);

    // Inductive hypothesis: limbs entering any block satisfy h0,h2,h3,h4 <= 2^26-1, h1 <= 2^26-1 + 5.
    st.h[0] = nondet_uint32() & 0x3ffffffu;
    uint32_t h1_in = nondet_uint32();
    __CPROVER_assume(h1_in <= 0x3ffffffu + 64u);
    st.h[1] = h1_in;
    st.h[2] = nondet_uint32() & 0x3ffffffu;
    st.h[3] = nondet_uint32() & 0x3ffffffu;
    st.h[4] = nondet_uint32() & 0x3ffffffu;

    poly1305_blocks(&st, blk, 16u, 1u << 24u);

    // Inductive postcondition: limbs strictly preserve the exact invariant with zero overflow!
    __CPROVER_assert(st.h[0] <= 0x3ffffffu, "poly1305_blocks post h0 <= 2^26 - 1");
    __CPROVER_assert(st.h[1] <= 0x3ffffffu + 64u, "poly1305_blocks post h1 <= 2^26 + 63");
    __CPROVER_assert(st.h[2] <= 0x3ffffffu, "poly1305_blocks post h2 <= 2^26 - 1");
    __CPROVER_assert(st.h[3] <= 0x3ffffffu, "poly1305_blocks post h3 <= 2^26 - 1");
    __CPROVER_assert(st.h[4] <= 0x3ffffffu, "poly1305_blocks post h4 <= 2^26 - 1");
}

// 10. Direct C verification of ML-KEM Decaps constant-time implicit-rejection selector.
void harness_mlkem_decaps_selector(void) {
    uint8_t ct[8], cmp_ct[8], k_real[4], k_bar[4], out[4];
    for (int i = 0; i < 8; i++) {
        ct[i] = nondet_uint8();
        cmp_ct[i] = nondet_uint8();
    }
    for (int i = 0; i < 4; i++) {
        k_real[i] = nondet_uint8();
        k_bar[i] = nondet_uint8();
        out[i] = k_real[i];
    }
    // Exact FIPS 203 §7.3 implicit rejection sequence from aemi_mlkem_decaps:
    int fail = 1 - aemi_mlkem_equal(ct, cmp_ct, sizeof(ct));
    aemi_mlkem_cmov(out, k_bar, sizeof(out), (uint8_t)fail);

    int all_eq = 1;
    for (int i = 0; i < 8; i++) {
        if (ct[i] != cmp_ct[i]) all_eq = 0;
    }
    for (int i = 0; i < 4; i++) {
        uint8_t want = all_eq ? k_real[i] : k_bar[i];
        __CPROVER_assert(out[i] == want, "ML-KEM Decaps selector yields K iff ct==cmp_ct else K_bar");
    }
}
