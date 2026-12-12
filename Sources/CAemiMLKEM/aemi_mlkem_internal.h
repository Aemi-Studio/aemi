//
//  aemi_mlkem_internal.h
//  CAemiMLKEM
//

#ifndef AEMI_MLKEM_INTERNAL_H
#define AEMI_MLKEM_INTERNAL_H

#include "include/CAemiMLKEM.h"
#include <limits.h>

_Static_assert(CHAR_BIT == 8, "CAemiMLKEM requires 8-bit bytes");
_Static_assert(sizeof(int16_t) == 2 && sizeof(int32_t) == 4 && sizeof(uint64_t) == 8, "Fixed-width integer size mismatch");
_Static_assert(sizeof(size_t) >= 4, "CAemiMLKEM requires at least 32-bit size_t");
_Static_assert(((-1) >> 1) == -1, "CAemiMLKEM requires two's-complement arithmetic right shift");

#define AEMI_MLKEM_N 256u
#define AEMI_MLKEM_Q 3329
#define AEMI_MLKEM_QINV (-3327)   // 3329 * (-3327) == 1 (mod 2^16)
#define AEMI_MLKEM_MONT_R2 1353   // 2^32 mod 3329
#define AEMI_MLKEM_INVNTT_F 1441  // 128^-1 * 2^32 mod 3329
#define AEMI_MLKEM_MAX_K 4u
#define AEMI_MLKEM_POLYBYTES 384u

#define AEMI_KECCAK_RATE_SHAKE128 168u
#define AEMI_KECCAK_RATE_SHAKE256 136u
#define AEMI_KECCAK_RATE_SHA3_256 136u
#define AEMI_KECCAK_RATE_SHA3_512 72u

typedef struct {
    int16_t coeffs[AEMI_MLKEM_N];
} aemi_mlkem_poly_t;

typedef struct {
    uint64_t s[25];
} aemi_keccak_state_t;

/// Bit-reversed 7-bit powers of zeta = 17 in Montgomery form (signed in [-1664, 1664]).
extern const int16_t aemi_mlkem_zetas[128];

/// Scalar Keccak-f[1600] reference and FIPS 202 helpers.
void aemi_keccak_f1600_scalar(uint64_t st[25]);
void aemi_shake128_absorb_once(aemi_keccak_state_t *st, const uint8_t *in, size_t inlen);
void aemi_shake128_squeezeblocks(uint8_t *out, size_t nblocks, aemi_keccak_state_t *st);
void aemi_shake256_absorb_once(aemi_keccak_state_t *st, const uint8_t *in, size_t inlen);
void aemi_shake256_squeezeblocks(uint8_t *out, size_t nblocks, aemi_keccak_state_t *st);

/// Multi-way Keccak-f[1600] backends.
void aemi_keccak_f1600_x2_scalar(uint64_t s0[25], uint64_t s1[25]);
void aemi_keccak_f1600_x4_scalar(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25]);

#if defined(__aarch64__)
void aemi_keccak_f1600_x2_neon_sha3(uint64_t s0[25], uint64_t s1[25]);
void aemi_mlkem_ntt_neon(int16_t r[256]);
void aemi_mlkem_invntt_neon(int16_t r[256]);
void aemi_mlkem_basemul_acc_neon(int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate);
void aemi_mlkem_poly_reduce_neon(int16_t r[256]);
void aemi_mlkem_poly_tomont_neon(int16_t r[256]);
#endif

#if defined(__x86_64__)
void aemi_keccak_f1600_x4_avx2(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25]);
void aemi_mlkem_ntt_avx2(int16_t r[256]);
void aemi_mlkem_invntt_avx2(int16_t r[256]);
void aemi_mlkem_basemul_acc_avx2(int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate);
void aemi_mlkem_poly_reduce_avx2(int16_t r[256]);
void aemi_mlkem_poly_tomont_avx2(int16_t r[256]);
#endif

/// Scalar reference polynomial arithmetic.
int16_t aemi_mlkem_mont_reduce(int32_t a);
int16_t aemi_mlkem_barrett_reduce(int16_t a);
void aemi_mlkem_ntt_scalar(int16_t r[256]);
void aemi_mlkem_invntt_scalar(int16_t r[256]);
void aemi_mlkem_basemul_acc_scalar(int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate);
void aemi_mlkem_poly_reduce_scalar(int16_t r[256]);
void aemi_mlkem_poly_tomont_scalar(int16_t r[256]);
void aemi_mlkem_poly_add(int16_t out[256], const int16_t a[256], const int16_t b[256]);
void aemi_mlkem_poly_sub(int16_t out[256], const int16_t a[256], const int16_t b[256]);
void aemi_mlkem_poly_tobytes(uint8_t r[384], const int16_t a[256]);
int aemi_mlkem_poly_frombytes_checked(int16_t r[256], const uint8_t a[384]);
void aemi_mlkem_poly_frommsg(int16_t r[256], const uint8_t msg[32]);
void aemi_mlkem_poly_tomsg(uint8_t msg[32], const int16_t a[256]);
void aemi_mlkem_poly_compress_d4(uint8_t r[128], const int16_t a[256]);
void aemi_mlkem_poly_decompress_d4(int16_t r[256], const uint8_t a[128]);
void aemi_mlkem_poly_compress_d5(uint8_t r[160], const int16_t a[256]);
void aemi_mlkem_poly_decompress_d5(int16_t r[256], const uint8_t a[160]);
void aemi_mlkem_poly_compress_d10(uint8_t r[320], const int16_t a[256]);
void aemi_mlkem_poly_decompress_d10(int16_t r[256], const uint8_t a[320]);
void aemi_mlkem_poly_compress_d11(uint8_t r[352], const int16_t a[256]);
void aemi_mlkem_poly_decompress_d11(int16_t r[256], const uint8_t a[352]);
void aemi_mlkem_cbd2(int16_t r[256], const uint8_t buf[128]);
void aemi_mlkem_cbd3(int16_t r[256], const uint8_t buf[192]);
size_t aemi_mlkem_rej_uniform(int16_t *r, size_t len, const uint8_t *buf, size_t buflen);

/// Backend-dispatched helpers used by `aemi_mlkem_kem.c`.
void aemi_mlkem_poly_reduce(int16_t r[256], int resolved_backend);
void aemi_mlkem_poly_tomont(int16_t r[256], int resolved_backend);
void aemi_mlkem_ntt_resolved(int16_t r[256], int resolved_backend);
void aemi_mlkem_invntt_resolved(int16_t r[256], int resolved_backend);
void aemi_mlkem_basemul_acc_resolved(
    int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate, int resolved_backend
);

/// Constant-time conditional copy: if `cond != 0`, copies `src` into `dst`, else leaves `dst` unchanged.
void aemi_mlkem_cmov(uint8_t *dst, const uint8_t *src, size_t len, uint8_t cond);

#endif
