//
//  CAemiMLKEM.h
//  CAemiMLKEM
//
//  NIST FIPS 203 ML-KEM (ML-KEM-512, ML-KEM-768, ML-KEM-1024) and FIPS 202 SHA-3 / SHAKE kernels
//  behind the Swift `AemiMLKEM` module. Each kernel has a portable constant-time C11 scalar reference
//  (the differential oracle) and SIMD backends dispatched at run time through `CAemiCPU`: ARM64 NEON,
//  ARM64 NEON+SHA3 (2-way parallel Keccak with hardware `eor3`/`rax1`/`xar`/`bcax`), and x86-64 AVX2
//  (4-way parallel Keccak and 16-lane NTT).
//
//  Timing: secret-bearing operations run inside `aemi_cpu_timing_safe_begin()` / `end()` (PSTATE.DIT),
//  avoid secret-dependent branches, table lookups, and variable-time integer division, and wipe stack
//  intermediates before returning.
//

#ifndef CAEMIMLKEM_H
#define CAEMIMLKEM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Execution backends for ML-KEM and Keccak kernels. `AEMI_MLKEM_FASTEST` selects the best this CPU supports.
typedef enum {
    AEMI_MLKEM_FASTEST = 0,
    AEMI_MLKEM_SCALAR = 1,
    AEMI_MLKEM_NEON = 2,
    AEMI_MLKEM_NEON_SHA3 = 3,
    AEMI_MLKEM_AVX2 = 4
} aemi_mlkem_backend_t;

/// FIPS 203 ML-KEM parameter sets, keyed by module rank `k`.
typedef enum {
    AEMI_MLKEM_512 = 2,
    AEMI_MLKEM_768 = 3,
    AEMI_MLKEM_1024 = 4
} aemi_mlkem_variant_t;

/// Status codes returned by ML-KEM operations (0 = success).
typedef enum {
    AEMI_MLKEM_OK = 0,
    AEMI_MLKEM_ERR_INVALID_VARIANT = -1,
    AEMI_MLKEM_ERR_INVALID_BUFFER_SIZE = -2,
    AEMI_MLKEM_ERR_INVALID_EK = -3,
    AEMI_MLKEM_ERR_INVALID_DK = -4
} aemi_mlkem_status_t;

/// Exact FIPS 203 byte sizes for each variant.
#define AEMI_MLKEM_SEED_BYTES 64u
#define AEMI_MLKEM_COIN_BYTES 32u
#define AEMI_MLKEM_SHARED_SECRET_BYTES 32u

#define AEMI_MLKEM512_EK_BYTES 800u
#define AEMI_MLKEM512_DK_BYTES 1632u
#define AEMI_MLKEM512_CT_BYTES 768u

#define AEMI_MLKEM768_EK_BYTES 1184u
#define AEMI_MLKEM768_DK_BYTES 2400u
#define AEMI_MLKEM768_CT_BYTES 1088u

#define AEMI_MLKEM1024_EK_BYTES 1568u
#define AEMI_MLKEM1024_DK_BYTES 3168u
#define AEMI_MLKEM1024_CT_BYTES 1568u

/// Resolves `requested` to the backend that actually runs on this CPU.
int aemi_mlkem_resolve(int requested);

/// Human-readable backend name: "scalar", "neon", "neon+sha3", "avx2".
const char *aemi_mlkem_backend_name(int backend);

/// Byte sizes for a variant (0 on invalid variant).
size_t aemi_mlkem_ek_bytes(int variant);
size_t aemi_mlkem_dk_bytes(int variant);
size_t aemi_mlkem_ct_bytes(int variant);

/// FIPS 202 one-shot hashes and extendable-output functions.
void aemi_sha3_256(uint8_t out[32], const uint8_t *input, size_t input_len);
void aemi_sha3_512(uint8_t out[64], const uint8_t *input, size_t input_len);
void aemi_shake128(uint8_t *out, size_t out_len, const uint8_t *input, size_t input_len);
void aemi_shake256(uint8_t *out, size_t out_len, const uint8_t *input, size_t input_len);

/// Runs 2-way parallel Keccak-f[1600] over two 25-word states (exposed for backend parity testing).
void aemi_keccak_f1600_x2(uint64_t s0[25], uint64_t s1[25], int backend);

/// Runs 4-way parallel Keccak-f[1600] over four 25-word states (exposed for backend parity testing).
void aemi_keccak_f1600_x4(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25], int backend);

/// FIPS 203 §7.2 encapsulation key modulus check (all 12-bit coefficients strictly < 3329).
/// Returns `AEMI_MLKEM_OK` if valid, otherwise `AEMI_MLKEM_ERR_INVALID_EK` or size/variant error.
int aemi_mlkem_validate_ek(int variant, const uint8_t *ek, size_t ek_len);

/// FIPS 203 Algorithm 16 (`ML-KEM.KeyGen_internal`): derives `(ek, dk)` from 64-byte `seed = d || z`.
int aemi_mlkem_keygen_derand(
    int variant,
    uint8_t *ek,
    size_t ek_len,
    uint8_t *dk,
    size_t dk_len,
    const uint8_t seed[64],
    int backend
);

/// FIPS 203 Algorithm 17 (`ML-KEM.Encaps_internal`): validates `ek` and encapsulates with 32-byte `m`.
int aemi_mlkem_encaps_derand(
    int variant,
    uint8_t *ct,
    size_t ct_len,
    uint8_t ss[32],
    const uint8_t *ek,
    size_t ek_len,
    const uint8_t m[32],
    int backend
);

/// FIPS 203 Algorithm 18 (`ML-KEM.Decaps_internal`): validates `dk` hash check and decapsulates `ct`
/// with constant-time implicit rejection on tampered ciphertexts.
int aemi_mlkem_decaps(
    int variant,
    uint8_t ss[32],
    const uint8_t *ct,
    size_t ct_len,
    const uint8_t *dk,
    size_t dk_len,
    int backend
);

/// Low-level polynomial primitives exposed for backend parity tests and microbenchmarks.
void aemi_mlkem_ntt(int16_t poly[256], int backend);
void aemi_mlkem_invntt(int16_t poly[256], int backend);
void aemi_mlkem_basemul_acc(int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate, int backend);

/// Constant-time memory wipe that the compiler may not remove as a dead store.
void aemi_mlkem_wipe(void *ptr, size_t len);

/// Constant-time byte comparison: returns 1 if equal, 0 if unequal.
int aemi_mlkem_equal(const uint8_t *a, const uint8_t *b, size_t len);

#ifdef __cplusplus
}
#endif

#endif
