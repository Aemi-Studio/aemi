//
//  aemi_aes_scalar.c
//  CAemiAEAD
//
//  Zero-table constant-time C11 AES-128/256 and NIST SP 800-38D GHASH reference oracle.
//  No lookup tables anywhere: S-box is computed algebraically in GF(2^8), GHASH uses branchless
//  bit-masking.
//

#include "aemi_aead_internal.h"

#include <string.h>

static inline uint8_t gf256_mul(uint8_t a, uint8_t b) {
    uint8_t p = 0u;
    for (int i = 0; i < 8; i++) {
        const uint8_t mask = (uint8_t)(-(int8_t)(b & 1u));
        p ^= (uint8_t)(mask & a);
        const uint8_t hi = (uint8_t)(-(int8_t)((a >> 7u) & 1u));
        a = (uint8_t)((uint8_t)(a << 1u) ^ (uint8_t)(hi & 0x1bu));
        b >>= 1u;
    }
    return p;
}

static inline uint8_t gf256_inv(uint8_t x) {
    const uint8_t x2 = gf256_mul(x, x);
    const uint8_t x3 = gf256_mul(x2, x);
    const uint8_t x6 = gf256_mul(x3, x3);
    const uint8_t x12 = gf256_mul(x6, x6);
    const uint8_t x14 = gf256_mul(x12, x2);
    const uint8_t x15 = gf256_mul(x14, x);
    const uint8_t x30 = gf256_mul(x15, x15);
    const uint8_t x60 = gf256_mul(x30, x30);
    const uint8_t x120 = gf256_mul(x60, x60);
    const uint8_t x240 = gf256_mul(x120, x120);
    return gf256_mul(x240, x14);
}

static inline uint8_t rol8(uint8_t x, unsigned int r) {
    return (uint8_t)((x << r) | (x >> (8u - r)));
}

static inline uint8_t ct_aes_sbox(uint8_t x) {
    const uint8_t y = gf256_inv(x);
    return (uint8_t)(y ^ rol8(y, 1u) ^ rol8(y, 2u) ^ rol8(y, 3u) ^ rol8(y, 4u) ^ 0x63u);
}

static inline uint8_t xtime(uint8_t x) {
    const uint8_t hi = (uint8_t)(-(int8_t)((x >> 7u) & 1u));
    return (uint8_t)((uint8_t)(x << 1u) ^ (uint8_t)(hi & 0x1bu));
}

void aemi_aes_expand_key_scalar(aemi_aes_gcm_ctx_t *ctx, const uint8_t *key, size_t key_len) {
    static const uint8_t rcon[10] = {0x01u, 0x02u, 0x04u, 0x08u, 0x10u, 0x20u, 0x40u, 0x80u, 0x1bu, 0x36u};
    const size_t nk = key_len >> 2u;              // 4 for AES-128, 8 for AES-256
    const size_t nk_mask = nk - 1u;               // 3 or 7 (division-free)
    const unsigned int nk_shift = (nk == 4u) ? 2u : 3u;
    const size_t nr = nk + 6u;                    // 10 or 14
    const size_t total_words = 4u * (nr + 1u);

    uint8_t w[60][4];
    for (size_t i = 0u; i < nk; i++) {
        w[i][0] = key[4u * i + 0u];
        w[i][1] = key[4u * i + 1u];
        w[i][2] = key[4u * i + 2u];
        w[i][3] = key[4u * i + 3u];
    }
    for (size_t i = nk; i < total_words; i++) {
        uint8_t temp[4];
        memcpy(temp, w[i - 1u], 4u);
        if ((i & nk_mask) == 0u) {
            const uint8_t t0 = temp[0];
            temp[0] = (uint8_t)(ct_aes_sbox(temp[1]) ^ rcon[(i >> nk_shift) - 1u]);
            temp[1] = ct_aes_sbox(temp[2]);
            temp[2] = ct_aes_sbox(temp[3]);
            temp[3] = ct_aes_sbox(t0);
        } else if (nk > 6u && (i & nk_mask) == 4u) {
            temp[0] = ct_aes_sbox(temp[0]);
            temp[1] = ct_aes_sbox(temp[1]);
            temp[2] = ct_aes_sbox(temp[2]);
            temp[3] = ct_aes_sbox(temp[3]);
        }
        for (size_t b = 0u; b < 4u; b++) {
            w[i][b] = (uint8_t)(w[i - nk][b] ^ temp[b]);
        }
    }

    ctx->rounds = (uint32_t)nr;
    for (size_t r = 0u; r <= nr; r++) {
        for (size_t c = 0u; c < 4u; c++) {
            memcpy(&ctx->round_keys[r][4u * c], w[4u * r + c], 4u);
        }
    }
    aemi_aead_wipe(w, sizeof(w));
}

void aemi_aes_encrypt_block_scalar(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    uint8_t s[16];
    for (size_t i = 0u; i < 16u; i++) {
        s[i] = (uint8_t)(in[i] ^ ctx->round_keys[0][i]);
    }
    for (uint32_t r = 1u; r <= ctx->rounds; r++) {
        // SubBytes
        for (size_t i = 0u; i < 16u; i++) {
            s[i] = ct_aes_sbox(s[i]);
        }
        // ShiftRows (column-major layout: row i, col c -> index 4*c + i)
        uint8_t tmp = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = tmp;
        tmp = s[2]; s[2] = s[10]; s[10] = tmp;
        tmp = s[6]; s[6] = s[14]; s[14] = tmp;
        tmp = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = tmp;

        // MixColumns (all rounds except final)
        if (r < ctx->rounds) {
            for (size_t c = 0u; c < 4u; c++) {
                uint8_t *col = &s[4u * c];
                const uint8_t a0 = col[0], a1 = col[1], a2 = col[2], a3 = col[3];
                const uint8_t t = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
                col[0] ^= (uint8_t)(t ^ xtime((uint8_t)(a0 ^ a1)));
                col[1] ^= (uint8_t)(t ^ xtime((uint8_t)(a1 ^ a2)));
                col[2] ^= (uint8_t)(t ^ xtime((uint8_t)(a2 ^ a3)));
                col[3] ^= (uint8_t)(t ^ xtime((uint8_t)(a3 ^ a0)));
            }
        }
        // AddRoundKey
        for (size_t i = 0u; i < 16u; i++) {
            s[i] ^= ctx->round_keys[r][i];
        }
    }
    memcpy(out, s, 16u);
    aemi_aead_wipe(s, sizeof(s));
}

void aemi_aes_ctr_xor_scalar(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    uint8_t ctr_blk[16];
    uint8_t ks[16];
    memcpy(ctr_blk, nonce, 12u);
    while (len > 0u) {
        aead_store32_be(ctr_blk + 12u, counter);
        counter++;
        aemi_aes_encrypt_block_scalar(ctx, ks, ctr_blk);
        const size_t take = len < 16u ? len : 16u;
        for (size_t i = 0u; i < take; i++) {
            out[i] = (uint8_t)(in[i] ^ ks[i]);
        }
        in += take;
        out += take;
        len -= take;
    }
    aemi_aead_wipe(ks, sizeof(ks));
}

void aemi_ghash_mul_scalar(uint64_t *x_hi, uint64_t *x_lo, uint64_t h_hi, uint64_t h_lo) {
    uint64_t z_hi = 0u, z_lo = 0u;
    uint64_t v_hi = h_hi, v_lo = h_lo;
    const uint64_t xh = *x_hi, xl = *x_lo;

    for (int i = 63; i >= 0; i--) {
        const uint64_t mask = (uint64_t)(-(int64_t)((xh >> (unsigned int)i) & 1u));
        z_hi ^= v_hi & mask;
        z_lo ^= v_lo & mask;
        const uint64_t lsb = (uint64_t)(-(int64_t)(v_lo & 1u));
        v_lo = (v_lo >> 1u) | (v_hi << 63u);
        v_hi = (v_hi >> 1u) ^ (lsb & 0xe100000000000000ULL);
    }
    for (int i = 63; i >= 0; i--) {
        const uint64_t mask = (uint64_t)(-(int64_t)((xl >> (unsigned int)i) & 1u));
        z_hi ^= v_hi & mask;
        z_lo ^= v_lo & mask;
        const uint64_t lsb = (uint64_t)(-(int64_t)(v_lo & 1u));
        v_lo = (v_lo >> 1u) | (v_hi << 63u);
        v_hi = (v_hi >> 1u) ^ (lsb & 0xe100000000000000ULL);
    }
    *x_hi = z_hi;
    *x_lo = z_lo;
}

void aemi_ghash_update_scalar(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
) {
    while (len >= 16u) {
        *y_hi ^= aead_load64_be(data);
        *y_lo ^= aead_load64_be(data + 8u);
        aemi_ghash_mul_scalar(y_hi, y_lo, ctx->h_hi[0], ctx->h_lo[0]);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t tail[16];
        memset(tail, 0, sizeof(tail));
        memcpy(tail, data, len);
        *y_hi ^= aead_load64_be(tail);
        *y_lo ^= aead_load64_be(tail + 8u);
        aemi_ghash_mul_scalar(y_hi, y_lo, ctx->h_hi[0], ctx->h_lo[0]);
        aemi_aead_wipe(tail, sizeof(tail));
    }
}

static void store_reflected_power(aemi_aes_gcm_ctx_t *ctx, size_t idx, uint64_t hi, uint64_t lo) {
    ctx->h_hi[idx] = hi;
    ctx->h_lo[idx] = lo;
    // Pre-shift left by 1 mod (t^128 + (0xc2 << 120) + 1) for 2-CLMUL hardware reduction.
    const uint64_t carry = (uint64_t)(-(int64_t)(hi >> 63u));
    const uint64_t new_hi = ((hi << 1u) | (lo >> 63u)) ^ (carry & 0xc200000000000000ULL);
    const uint64_t new_lo = (lo << 1u) ^ (carry & 1ULL);
    ctx->h_ref_hi[idx] = new_hi;
    ctx->h_ref_lo[idx] = new_lo;
}

void aemi_ghash_precompute_powers(aemi_aes_gcm_ctx_t *ctx, const uint8_t h_bytes[16]) {
    const uint64_t h1_hi = aead_load64_be(h_bytes);
    const uint64_t h1_lo = aead_load64_be(h_bytes + 8u);
    store_reflected_power(ctx, 0u, h1_hi, h1_lo);

    uint64_t p_hi = h1_hi, p_lo = h1_lo;
    for (size_t i = 1u; i < 4u; i++) {
        aemi_ghash_mul_scalar(&p_hi, &p_lo, h1_hi, h1_lo);
        store_reflected_power(ctx, i, p_hi, p_lo);
    }
}
