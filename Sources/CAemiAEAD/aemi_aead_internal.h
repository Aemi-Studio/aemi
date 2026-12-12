//
//  aemi_aead_internal.h
//  CAemiAEAD
//

#ifndef AEMI_AEAD_INTERNAL_H
#define AEMI_AEAD_INTERNAL_H

#include "include/CAemiAEAD.h"
#include <limits.h>

_Static_assert(CHAR_BIT == 8, "CAemiAEAD requires 8-bit bytes");
_Static_assert(sizeof(uint32_t) == 4 && sizeof(uint64_t) == 8, "Fixed-width integer size mismatch");
_Static_assert(sizeof(size_t) >= 4, "CAemiAEAD requires at least 32-bit size_t");
_Static_assert(((-1) >> 1) == -1, "CAemiAEAD requires two's-complement arithmetic right shift");

#if !defined(__BYTE_ORDER__) || (__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
#define AEMI_AEAD_LITTLE_ENDIAN 1
#else
#define AEMI_AEAD_LITTLE_ENDIAN 0
#endif

static inline uint32_t aead_load32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24u) | ((uint32_t)p[1] << 16u) | ((uint32_t)p[2] << 8u) | (uint32_t)p[3];
}

static inline void aead_store32_be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24u);
    p[1] = (uint8_t)(v >> 16u);
    p[2] = (uint8_t)(v >> 8u);
    p[3] = (uint8_t)(v);
}

static inline uint64_t aead_load64_be(const uint8_t *p) {
    return ((uint64_t)p[0] << 56u) | ((uint64_t)p[1] << 48u) | ((uint64_t)p[2] << 40u) | ((uint64_t)p[3] << 32u) |
           ((uint64_t)p[4] << 24u) | ((uint64_t)p[5] << 16u) | ((uint64_t)p[6] << 8u) | (uint64_t)p[7];
}

static inline void aead_store64_be(uint8_t *p, uint64_t v) {
    p[0] = (uint8_t)(v >> 56u);
    p[1] = (uint8_t)(v >> 48u);
    p[2] = (uint8_t)(v >> 40u);
    p[3] = (uint8_t)(v >> 32u);
    p[4] = (uint8_t)(v >> 24u);
    p[5] = (uint8_t)(v >> 16u);
    p[6] = (uint8_t)(v >> 8u);
    p[7] = (uint8_t)(v);
}

static inline uint32_t aead_load32_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8u) | ((uint32_t)p[2] << 16u) | ((uint32_t)p[3] << 24u);
}

static inline void aead_store32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8u);
    p[2] = (uint8_t)(v >> 16u);
    p[3] = (uint8_t)(v >> 24u);
}

static inline void aead_store64_le(uint8_t *p, uint64_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8u);
    p[2] = (uint8_t)(v >> 16u);
    p[3] = (uint8_t)(v >> 24u);
    p[4] = (uint8_t)(v >> 32u);
    p[5] = (uint8_t)(v >> 40u);
    p[6] = (uint8_t)(v >> 48u);
    p[7] = (uint8_t)(v >> 56u);
}

/// Scalar constant-time AES + GHASH internals.
void aemi_aes_expand_key_scalar(aemi_aes_gcm_ctx_t *ctx, const uint8_t *key, size_t key_len);
void aemi_aes_encrypt_block_scalar(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]);
void aemi_aes_ctr_xor_scalar(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
void aemi_ghash_mul_scalar(uint64_t *x_hi, uint64_t *x_lo, uint64_t h_hi, uint64_t h_lo);
void aemi_ghash_update_scalar(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
);
void aemi_ghash_precompute_powers(aemi_aes_gcm_ctx_t *ctx, const uint8_t h_bytes[16]);

/// ARM64 FEAT_AES + FEAT_PMULL internals.
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
void aemi_aes_encrypt_block_arm64(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]);
void aemi_aes_ctr_xor_arm64(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
void aemi_ghash_update_arm64(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
);
void aemi_chacha20_xor_neon(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
#endif

/// x86-64 AES-NI + PCLMULQDQ + AVX2 internals.
#if defined(__x86_64__)
void aemi_aes_encrypt_block_x86(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]);
void aemi_aes_ctr_xor_x86(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
void aemi_ghash_update_x86(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
);
void aemi_chacha20_xor_avx2(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
#endif

/// Scalar ChaCha20 + Poly1305 internals.
void aemi_chacha20_xor_scalar(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
);
void aemi_poly1305_mac_aead(
    uint8_t tag[16],
    const uint8_t otk[32],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t ct_len
);

#endif
