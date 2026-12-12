//
//  aemi_aead_cpu.c
//  CAemiAEAD
//
//  Runtime dispatch via `CAemiCPU`, PSTATE.DIT timing-safe scopes, AEAD seal/open with wipe-on-error,
//  and constant-time comparison/wipe.
//

#include "aemi_aead_internal.h"

#include <CAemiCPU.h>
#include <string.h>

int aemi_aead_resolve_aes(int requested) {
    if (requested == AEMI_AEAD_SCALAR) {
        return AEMI_AEAD_SCALAR;
    }
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    if ((requested == AEMI_AEAD_FASTEST || requested == AEMI_AEAD_ARM64_CRYPTO) &&
        AEMI_CPU_HAS(AES) && AEMI_CPU_HAS(PMULL)) {
        return AEMI_AEAD_ARM64_CRYPTO;
    }
#endif
#if defined(__x86_64__)
    if ((requested == AEMI_AEAD_FASTEST || requested == AEMI_AEAD_X86_AESNI) &&
        AEMI_CPU_HAS(AESNI) && AEMI_CPU_HAS(PCLMUL)) {
        return AEMI_AEAD_X86_AESNI;
    }
#endif
    return AEMI_AEAD_SCALAR;
}

int aemi_aead_resolve_chacha(int requested) {
    if (requested == AEMI_AEAD_SCALAR) {
        return AEMI_AEAD_SCALAR;
    }
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    if (requested == AEMI_AEAD_FASTEST || requested == AEMI_AEAD_NEON) {
        return AEMI_AEAD_NEON;
    }
#endif
#if defined(__x86_64__)
    if ((requested == AEMI_AEAD_FASTEST || requested == AEMI_AEAD_AVX2) && AEMI_CPU_HAS(AVX2)) {
        return AEMI_AEAD_AVX2;
    }
#endif
    return AEMI_AEAD_SCALAR;
}

const char *aemi_aead_backend_name(int backend) {
    switch (backend) {
    case AEMI_AEAD_ARM64_CRYPTO: return "arm64-aes-pmull";
    case AEMI_AEAD_X86_AESNI: return "x86-aesni-pclmul";
    case AEMI_AEAD_NEON: return "neon";
    case AEMI_AEAD_AVX2: return "avx2";
    default: return "scalar";
    }
}

/// `memset` reached through a volatile function pointer so the optimiser cannot eliminate the wipe.
static void *(*const volatile aemi_aead_memset)(void *, int, size_t) = memset;

#if defined(__GNUC__) || defined(__clang__)
__attribute__((noinline))
#endif
void aemi_aead_wipe(void *ptr, size_t len) {
    if (ptr == NULL || len == 0u) {
        return;
    }
    (void)aemi_aead_memset(ptr, 0, len);
    __asm__ __volatile__("" : : "r"(ptr) : "memory");
}

int aemi_aead_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint32_t diff = 0u;
    for (size_t i = 0u; i < len; i++) {
        diff |= (uint32_t)(a[i] ^ b[i]);
        // Per-iteration barrier prevents the compiler from inserting an early-exit branch.
        __asm__ __volatile__("" : "+r"(diff));
    }
    const int eq = (int)(1u - ((diff | (0u - diff)) >> 31u));
    aemi_cpu_timing_safe_end(token);
    return eq;
}

static void aes_ecb_resolved(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    switch (ctx->resolved_backend) {
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    case AEMI_AEAD_ARM64_CRYPTO:
        aemi_aes_encrypt_block_arm64(ctx, out, in);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_AEAD_X86_AESNI:
        aemi_aes_encrypt_block_x86(ctx, out, in);
        return;
#endif
    default:
        aemi_aes_encrypt_block_scalar(ctx, out, in);
        return;
    }
}

static void aes_ctr_resolved(
    const aemi_aes_gcm_ctx_t *ctx, const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    switch (ctx->resolved_backend) {
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    case AEMI_AEAD_ARM64_CRYPTO:
        aemi_aes_ctr_xor_arm64(ctx, nonce, counter, in, out, len);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_AEAD_X86_AESNI:
        aemi_aes_ctr_xor_x86(ctx, nonce, counter, in, out, len);
        return;
#endif
    default:
        aemi_aes_ctr_xor_scalar(ctx, nonce, counter, in, out, len);
        return;
    }
}

static void ghash_update_resolved(
    const aemi_aes_gcm_ctx_t *ctx, uint64_t *y_hi, uint64_t *y_lo, const uint8_t *data, size_t len
) {
    switch (ctx->resolved_backend) {
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    case AEMI_AEAD_ARM64_CRYPTO:
        aemi_ghash_update_arm64(ctx, y_hi, y_lo, data, len);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_AEAD_X86_AESNI:
        aemi_ghash_update_x86(ctx, y_hi, y_lo, data, len);
        return;
#endif
    default:
        aemi_ghash_update_scalar(ctx, y_hi, y_lo, data, len);
        return;
    }
}

int aemi_aes_gcm_init(aemi_aes_gcm_ctx_t *ctx, const uint8_t *key, size_t key_len, int backend) {
    if (ctx == NULL || key == NULL) {
        return AEMI_AEAD_ERR_INVALID_ARG;
    }
    if (key_len != 16u && key_len != 32u) {
        return AEMI_AEAD_ERR_INVALID_KEY_SIZE;
    }
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    memset(ctx, 0, sizeof(*ctx));
    ctx->resolved_backend = aemi_aead_resolve_aes(backend);
    aemi_aes_expand_key_scalar(ctx, key, key_len);

    uint8_t zero[16] = {0};
    uint8_t h_bytes[16];
    aes_ecb_resolved(ctx, h_bytes, zero);
    aemi_ghash_precompute_powers(ctx, h_bytes);
    aemi_aead_wipe(h_bytes, sizeof(h_bytes));
    aemi_cpu_timing_safe_end(token);
    return AEMI_AEAD_OK;
}

void aemi_aes_gcm_wipe(aemi_aes_gcm_ctx_t *ctx) {
    aemi_aead_wipe(ctx, sizeof(*ctx));
}

void aemi_aes_ecb_block(const aemi_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]) {
    if (ctx == NULL || out == NULL || in == NULL) {
        return;
    }
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    aes_ecb_resolved(ctx, out, in);
    aemi_cpu_timing_safe_end(token);
}

static void gcm_compute_tag(
    const aemi_aes_gcm_ctx_t *ctx,
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t len,
    uint8_t tag[16]
) {
    uint64_t y_hi = 0u, y_lo = 0u;
    if (aad_len > 0u) {
        ghash_update_resolved(ctx, &y_hi, &y_lo, aad, aad_len);
    }
    if (len > 0u) {
        ghash_update_resolved(ctx, &y_hi, &y_lo, ciphertext, len);
    }
    uint8_t len_blk[16];
    aead_store64_be(len_blk + 0u, (uint64_t)aad_len * 8u);
    aead_store64_be(len_blk + 8u, (uint64_t)len * 8u);
    ghash_update_resolved(ctx, &y_hi, &y_lo, len_blk, 16u);

    uint8_t j0[16];
    uint8_t s0[16];
    memcpy(j0, nonce, 12u);
    aead_store32_be(j0 + 12u, 1u);
    aes_ecb_resolved(ctx, s0, j0);

    uint8_t ghash_bytes[16];
    aead_store64_be(ghash_bytes + 0u, y_hi);
    aead_store64_be(ghash_bytes + 8u, y_lo);
    for (size_t i = 0u; i < 16u; i++) {
        tag[i] = (uint8_t)(ghash_bytes[i] ^ s0[i]);
    }
    aemi_aead_wipe(s0, sizeof(s0));
    aemi_aead_wipe(ghash_bytes, sizeof(ghash_bytes));
    aemi_aead_wipe(j0, sizeof(j0));
}

int aemi_aes_gcm_seal(
    const aemi_aes_gcm_ctx_t *ctx,
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *plaintext,
    size_t len,
    uint8_t *ciphertext,
    uint8_t tag[16]
) {
    if (ctx == NULL || nonce == NULL || tag == NULL ||
        (len > 0u && (plaintext == NULL || ciphertext == NULL)) ||
        (aad_len > 0u && aad == NULL)) {
        return AEMI_AEAD_ERR_INVALID_ARG;
    }
    if ((uint64_t)len > AEMI_AES_GCM_MAX_PLAINTEXT_BYTES ||
        (uint64_t)aad_len > AEMI_AES_GCM_MAX_AAD_BYTES) {
        return AEMI_AEAD_ERR_INPUT_TOO_LONG;
    }
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    if (len > 0u) {
        aes_ctr_resolved(ctx, nonce, 2u, plaintext, ciphertext, len);
    }
    gcm_compute_tag(ctx, nonce, aad, aad_len, ciphertext, len, tag);
    aemi_cpu_timing_safe_end(token);
    return AEMI_AEAD_OK;
}

int aemi_aes_gcm_open(
    const aemi_aes_gcm_ctx_t *ctx,
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t len,
    const uint8_t tag[16],
    uint8_t *plaintext
) {
    if (ctx == NULL || nonce == NULL || tag == NULL ||
        (len > 0u && (ciphertext == NULL || plaintext == NULL)) ||
        (aad_len > 0u && aad == NULL)) {
        return AEMI_AEAD_ERR_INVALID_ARG;
    }
    if ((uint64_t)len > AEMI_AES_GCM_MAX_PLAINTEXT_BYTES ||
        (uint64_t)aad_len > AEMI_AES_GCM_MAX_AAD_BYTES) {
        return AEMI_AEAD_ERR_INPUT_TOO_LONG;
    }
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    // Authenticate ciphertext BEFORE decrypting so in-place callers never see unauthenticated bytes.
    uint8_t expected[16];
    gcm_compute_tag(ctx, nonce, aad, aad_len, ciphertext, len, expected);
    const int ok = aemi_aead_equal(expected, tag, 16u);
    aemi_aead_wipe(expected, sizeof(expected));
    if (!ok) {
        if (len > 0u) {
            aemi_aead_wipe(plaintext, len);
        }
        aemi_cpu_timing_safe_end(token);
        return AEMI_AEAD_ERR_AUTH_FAILED;
    }
    if (len > 0u) {
        aes_ctr_resolved(ctx, nonce, 2u, ciphertext, plaintext, len);
    }
    aemi_cpu_timing_safe_end(token);
    return AEMI_AEAD_OK;
}

static void chacha20_xor_resolved(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len, int resolved_backend
) {
    switch (resolved_backend) {
#if defined(__aarch64__) && AEMI_AEAD_LITTLE_ENDIAN
    case AEMI_AEAD_NEON:
        aemi_chacha20_xor_neon(key, nonce, counter, in, out, len);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_AEAD_AVX2:
        aemi_chacha20_xor_avx2(key, nonce, counter, in, out, len);
        return;
#endif
    default:
        aemi_chacha20_xor_scalar(key, nonce, counter, in, out, len);
        return;
    }
}

int aemi_chacha20_poly1305_seal(
    const uint8_t key[32],
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *plaintext,
    size_t len,
    uint8_t *ciphertext,
    uint8_t tag[16],
    int backend
) {
    if (key == NULL || nonce == NULL || tag == NULL ||
        (len > 0u && (plaintext == NULL || ciphertext == NULL)) ||
        (aad_len > 0u && aad == NULL)) {
        return AEMI_AEAD_ERR_INVALID_ARG;
    }
    if ((uint64_t)len > AEMI_CHACHA20_MAX_PLAINTEXT_BYTES) {
        return AEMI_AEAD_ERR_INPUT_TOO_LONG;
    }
    const int resolved = aemi_aead_resolve_chacha(backend);
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();

    uint8_t poly_block[64];
    aemi_chacha20_block(poly_block, key, 0u, nonce);
    if (len > 0u) {
        chacha20_xor_resolved(key, nonce, 1u, plaintext, ciphertext, len, resolved);
    }
    aemi_poly1305_mac_aead(tag, poly_block, aad, aad_len, ciphertext, len);
    aemi_aead_wipe(poly_block, sizeof(poly_block));
    aemi_cpu_timing_safe_end(token);
    return AEMI_AEAD_OK;
}

int aemi_chacha20_poly1305_open(
    const uint8_t key[32],
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t len,
    const uint8_t tag[16],
    uint8_t *plaintext,
    int backend
) {
    if (key == NULL || nonce == NULL || tag == NULL ||
        (len > 0u && (ciphertext == NULL || plaintext == NULL)) ||
        (aad_len > 0u && aad == NULL)) {
        return AEMI_AEAD_ERR_INVALID_ARG;
    }
    if ((uint64_t)len > AEMI_CHACHA20_MAX_PLAINTEXT_BYTES) {
        return AEMI_AEAD_ERR_INPUT_TOO_LONG;
    }
    const int resolved = aemi_aead_resolve_chacha(backend);
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();

    uint8_t poly_block[64];
    uint8_t expected[16];
    aemi_chacha20_block(poly_block, key, 0u, nonce);
    aemi_poly1305_mac_aead(expected, poly_block, aad, aad_len, ciphertext, len);
    const int ok = aemi_aead_equal(expected, tag, 16u);
    aemi_aead_wipe(poly_block, sizeof(poly_block));
    aemi_aead_wipe(expected, sizeof(expected));
    if (!ok) {
        if (len > 0u) {
            aemi_aead_wipe(plaintext, len);
        }
        aemi_cpu_timing_safe_end(token);
        return AEMI_AEAD_ERR_AUTH_FAILED;
    }
    if (len > 0u) {
        chacha20_xor_resolved(key, nonce, 1u, ciphertext, plaintext, len, resolved);
    }
    aemi_cpu_timing_safe_end(token);
    return AEMI_AEAD_OK;
}
