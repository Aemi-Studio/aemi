//
//  CAemiAEAD.h
//  CAemiAEAD
//
//  High-performance, constant-time AEAD kernels for TLS 1.3 and QUIC (macOS + Linux, zero
//  BoringSSL): AES-128-GCM, AES-256-GCM (NIST SP 800-38D), AES-ECB single-block (RFC 9001 §5.4.3
//  QUIC header protection), and ChaCha20-Poly1305 + ChaCha20 HP (RFC 8439 / RFC 9001 §5.4.4).
//
//  Every primitive has a constant-time C11 scalar reference (zero S-box cache-timing tables, zero
//  secret-dependent branches) and hardware SIMD backends dispatched via `CAemiCPU`:
//  - ARM64: FEAT_AES + FEAT_PMULL (4-block interleaved CTR + Karatsuba PMULL GHASH), NEON 4x ChaCha20
//  - x86-64: AES-NI + PCLMULQDQ (4-block interleaved CTR + Karatsuba PCLMUL GHASH), AVX2 8x ChaCha20
//

#ifndef CAEMIAEAD_H
#define CAEMIAEAD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    ADF_AEAD_FASTEST = 0,
    ADF_AEAD_SCALAR = 1,
    ADF_AEAD_ARM64_CRYPTO = 2,
    ADF_AEAD_X86_AESNI = 3,
    ADF_AEAD_NEON = 4,
    ADF_AEAD_AVX2 = 5
} adf_aead_backend_t;

typedef enum {
    ADF_AEAD_OK = 0,
    ADF_AEAD_ERR_INVALID_KEY_SIZE = -1,
    ADF_AEAD_ERR_INVALID_NONCE_SIZE = -2,
    ADF_AEAD_ERR_AUTH_FAILED = -3,
    ADF_AEAD_ERR_INVALID_ARG = -4,
    ADF_AEAD_ERR_INPUT_TOO_LONG = -5
} adf_aead_status_t;

/// NIST SP 800-38D §5.2.1.1 maximum AES-GCM plaintext length: (2^39 - 256) bits = 2^36 - 32 bytes.
/// Enforcing this prevents the 32-bit `inc32` CTR counter from wrapping back to J0 (counter = 1).
#define ADF_AES_GCM_MAX_PLAINTEXT_BYTES ((UINT64_C(1) << 36) - UINT64_C(32))

/// NIST SP 800-38D §5.2.1.1 maximum AES-GCM AAD length: (2^64 - 1) bits -> 2^61 - 1 bytes.
/// Enforcing this prevents `aad_len * 8` from overflowing uint64_t in the GHASH length block.
#define ADF_AES_GCM_MAX_AAD_BYTES ((UINT64_C(1) << 61) - UINT64_C(1))

/// RFC 8439 §2.4 maximum ChaCha20-Poly1305 plaintext length: (2^32 - 1) blocks = 2^38 - 64 bytes.
/// Enforcing this prevents the 32-bit block counter from wrapping to 0 (the Poly1305 OTK block).
#define ADF_CHACHA20_MAX_PLAINTEXT_BYTES (UINT64_C(0xFFFFFFFF) * UINT64_C(64))

/// Pre-expanded AES-128 or AES-256 key schedule + GHASH H^1..H^4 powers (allocated once per epoch).
typedef struct {
    /// Round keys as 16-byte blocks (11 for AES-128, 15 for AES-256).
    uint8_t round_keys[15][16];
    /// Standard NIST GHASH powers H^1..H^4 (big-endian 128-bit: hi = bytes 0..7, lo = bytes 8..15).
    uint64_t h_hi[4];
    uint64_t h_lo[4];
    /// Reflected shifted-by-1 GHASH powers for 2-CLMUL hardware reduction (H^i << 1 mod P_ref).
    uint64_t h_ref_hi[4];
    uint64_t h_ref_lo[4];
    /// 10 for AES-128, 14 for AES-256.
    uint32_t rounds;
    /// Resolved backend used to initialize this context.
    int resolved_backend;
} adf_aes_gcm_ctx_t;

/// Resolves the AES-GCM backend (`ADF_AEAD_ARM64_CRYPTO`, `ADF_AEAD_X86_AESNI`, or `ADF_AEAD_SCALAR`).
int adf_aead_resolve_aes(int requested);

/// Resolves the ChaCha20-Poly1305 backend (`ADF_AEAD_NEON`, `ADF_AEAD_AVX2`, or `ADF_AEAD_SCALAR`).
int adf_aead_resolve_chacha(int requested);

const char *adf_aead_backend_name(int backend);

/// Expands a 16-byte (AES-128) or 32-byte (AES-256) key and precomputes GHASH H^1..H^4 powers.
int adf_aes_gcm_init(adf_aes_gcm_ctx_t *ctx, const uint8_t *key, size_t key_len, int backend);

/// Wipes an AES-GCM context in place without dead-store elimination.
void adf_aes_gcm_wipe(adf_aes_gcm_ctx_t *ctx);

/// Encrypts one 16-byte block with AES-ECB (RFC 9001 §5.4.3 QUIC header protection mask).
void adf_aes_ecb_block(const adf_aes_gcm_ctx_t *ctx, uint8_t out[16], const uint8_t in[16]);

/// NIST SP 800-38D AES-GCM authenticated encryption (12-byte nonce, 16-byte tag).
/// `out` may equal `plaintext` (in-place) or be non-overlapping.
int adf_aes_gcm_seal(
    const adf_aes_gcm_ctx_t *ctx,
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *plaintext,
    size_t len,
    uint8_t *ciphertext,
    uint8_t tag[16]
);

/// NIST SP 800-38D AES-GCM authenticated decryption (12-byte nonce, 16-byte tag).
/// On authentication failure, wipes `plaintext[0..<len]` and returns `ADF_AEAD_ERR_AUTH_FAILED`.
int adf_aes_gcm_open(
    const adf_aes_gcm_ctx_t *ctx,
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t len,
    const uint8_t tag[16],
    uint8_t *plaintext
);

/// RFC 8439 ChaCha20-Poly1305 authenticated encryption (32-byte key, 12-byte nonce, 16-byte tag).
int adf_chacha20_poly1305_seal(
    const uint8_t key[32],
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *plaintext,
    size_t len,
    uint8_t *ciphertext,
    uint8_t tag[16],
    int backend
);

/// RFC 8439 ChaCha20-Poly1305 authenticated decryption. Wipes `plaintext` on tag mismatch.
int adf_chacha20_poly1305_open(
    const uint8_t key[32],
    const uint8_t nonce[12],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t len,
    const uint8_t tag[16],
    uint8_t *plaintext,
    int backend
);

/// Single RFC 8439 ChaCha20 keystream block (64 bytes) — used for RFC 9001 §5.4.4 QUIC header protection.
void adf_chacha20_block(uint8_t out[64], const uint8_t key[32], uint32_t counter, const uint8_t nonce[12]);

/// Constant-time memory wipe and comparison.
void adf_aead_wipe(void *ptr, size_t len);
int adf_aead_equal(const uint8_t *a, const uint8_t *b, size_t len);

#ifdef __cplusplus
}
#endif

#endif
