//
//  aemi_crypto_cpu.c
//  CAemiArgon2
//
//  Which backends this CPU runs, from CAemiCPU's shared feature set: SHA3 is a compile-time constant on Apple silicon,
//  and AVX2 runs under Rosetta 2 when Rosetta advertises it.
//

#include "aemi_argon2_internal.h"

#include <CAemiCPU.h>

static int aemi_crypto_has(int backend) {
    switch (backend) {
    case AEMI_CRYPTO_SCALAR: return 1;
#if defined(__aarch64__)
    case AEMI_CRYPTO_NEON: return 1;
    case AEMI_CRYPTO_NEON_SHA3: return AEMI_CPU_HAS(SHA3);
#endif
#if defined(__x86_64__)
    case AEMI_CRYPTO_SSSE3: return AEMI_CPU_HAS(SSSE3);
    case AEMI_CRYPTO_AVX2: return AEMI_CPU_HAS(AVX2);
#endif
    default: return 0;
    }
}

int aemi_crypto_resolve(int requested) {
    // From the best down: what FASTEST means, and where a named backend this CPU lacks falls to.
    static const int order[] = {AEMI_CRYPTO_NEON_SHA3, AEMI_CRYPTO_NEON, AEMI_CRYPTO_AVX2, AEMI_CRYPTO_SSSE3, AEMI_CRYPTO_SCALAR};
    if (requested > AEMI_CRYPTO_FASTEST && requested <= AEMI_CRYPTO_AVX2 && aemi_crypto_has(requested)) {
        return requested;
    }
    int below = requested == AEMI_CRYPTO_FASTEST;
    for (size_t index = 0; index < sizeof order / sizeof order[0]; index++) {
        if (order[index] == requested) {
            below = 1;
        } else if (below && aemi_crypto_has(order[index])) {
            return order[index];
        }
    }
    return AEMI_CRYPTO_SCALAR;
}

const char *aemi_crypto_backend_name(int backend) {
    switch (aemi_crypto_resolve(backend)) {
    case AEMI_CRYPTO_NEON: return "neon";
    case AEMI_CRYPTO_NEON_SHA3: return "neon+sha3";
    case AEMI_CRYPTO_SSSE3: return "ssse3";
    case AEMI_CRYPTO_AVX2: return "avx2";
    default: return "scalar";
    }
}

aemi_argon2_block_fn aemi_argon2_block_function(int backend) {
    switch (aemi_crypto_resolve(backend)) {
#if defined(__aarch64__)
    case AEMI_CRYPTO_NEON: return aemi_argon2_block_neon;
    case AEMI_CRYPTO_NEON_SHA3: return aemi_argon2_block_neon_sha3;
#endif
#if defined(__x86_64__)
    case AEMI_CRYPTO_SSSE3: return aemi_argon2_block_ssse3;
    case AEMI_CRYPTO_AVX2: return aemi_argon2_block_avx2;
#endif
    default: return aemi_argon2_block_scalar;
    }
}

void aemi_argon2_block(uint64_t *next, const uint64_t *prev, const uint64_t *ref, int with_xor, int backend) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    aemi_argon2_block_function(backend)(next, prev, ref, with_xor);
    aemi_cpu_timing_safe_end(token);
}

void aemi_blake2b_compress(uint64_t state[8], const uint64_t block[16], uint64_t count_low, uint64_t count_high,
                          int last, int backend) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    switch (aemi_crypto_resolve(backend)) {
#if defined(__aarch64__)
    case AEMI_CRYPTO_NEON: aemi_blake2b_compress_neon(state, block, count_low, count_high, last, 0); break;
    case AEMI_CRYPTO_NEON_SHA3: aemi_blake2b_compress_neon(state, block, count_low, count_high, last, 1); break;
#endif
    default: aemi_blake2b_compress_scalar(state, block, count_low, count_high, last); break;
    }
    aemi_cpu_timing_safe_end(token);
}
