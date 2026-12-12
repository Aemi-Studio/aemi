//
//  aemi_mlkem_cpu.c
//  CAemiMLKEM
//
//  Runtime backend resolution via `CAemiCPU`, PSTATE.DIT timing-safe scopes, and constant-time primitives.
//

#include "aemi_mlkem_internal.h"

#include <CAemiCPU.h>
#include <string.h>

static int mlkem_has_backend(int backend) {
    switch (backend) {
    case AEMI_MLKEM_SCALAR: return 1;
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON: return 1;
    case AEMI_MLKEM_NEON_SHA3: return AEMI_CPU_HAS(SHA3);
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2: return AEMI_CPU_HAS(AVX2);
#endif
    default: return 0;
    }
}

int aemi_mlkem_resolve(int requested) {
    static const int order[] = {AEMI_MLKEM_NEON_SHA3, AEMI_MLKEM_NEON, AEMI_MLKEM_AVX2, AEMI_MLKEM_SCALAR};
    if (requested > AEMI_MLKEM_FASTEST && requested <= AEMI_MLKEM_AVX2 && mlkem_has_backend(requested)) {
        return requested;
    }
    int below = requested == AEMI_MLKEM_FASTEST;
    for (size_t i = 0; i < sizeof(order) / sizeof(order[0]); i++) {
        if (order[i] == requested) {
            below = 1;
        } else if (below && mlkem_has_backend(order[i])) {
            return order[i];
        }
    }
    return AEMI_MLKEM_SCALAR;
}

const char *aemi_mlkem_backend_name(int backend) {
    switch (aemi_mlkem_resolve(backend)) {
    case AEMI_MLKEM_NEON: return "neon";
    case AEMI_MLKEM_NEON_SHA3: return "neon+sha3";
    case AEMI_MLKEM_AVX2: return "avx2";
    default: return "scalar";
    }
}

size_t aemi_mlkem_ek_bytes(int variant) {
    switch (variant) {
    case AEMI_MLKEM_512: return AEMI_MLKEM512_EK_BYTES;
    case AEMI_MLKEM_768: return AEMI_MLKEM768_EK_BYTES;
    case AEMI_MLKEM_1024: return AEMI_MLKEM1024_EK_BYTES;
    default: return 0u;
    }
}

size_t aemi_mlkem_dk_bytes(int variant) {
    switch (variant) {
    case AEMI_MLKEM_512: return AEMI_MLKEM512_DK_BYTES;
    case AEMI_MLKEM_768: return AEMI_MLKEM768_DK_BYTES;
    case AEMI_MLKEM_1024: return AEMI_MLKEM1024_DK_BYTES;
    default: return 0u;
    }
}

size_t aemi_mlkem_ct_bytes(int variant) {
    switch (variant) {
    case AEMI_MLKEM_512: return AEMI_MLKEM512_CT_BYTES;
    case AEMI_MLKEM_768: return AEMI_MLKEM768_CT_BYTES;
    case AEMI_MLKEM_1024: return AEMI_MLKEM1024_CT_BYTES;
    default: return 0u;
    }
}

void aemi_keccak_f1600_x2(uint64_t s0[25], uint64_t s1[25], int backend) {
    switch (aemi_mlkem_resolve(backend)) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON_SHA3:
        aemi_keccak_f1600_x2_neon_sha3(s0, s1);
        return;
#endif
    default:
        aemi_keccak_f1600_x2_scalar(s0, s1);
        return;
    }
}

void aemi_keccak_f1600_x4(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25], int backend) {
    switch (aemi_mlkem_resolve(backend)) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON_SHA3:
        aemi_keccak_f1600_x2_neon_sha3(s0, s1);
        aemi_keccak_f1600_x2_neon_sha3(s2, s3);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_keccak_f1600_x4_avx2(s0, s1, s2, s3);
        return;
#endif
    default:
        aemi_keccak_f1600_x4_scalar(s0, s1, s2, s3);
        return;
    }
}

void aemi_mlkem_ntt_resolved(int16_t r[256], int resolved_backend) {
    switch (resolved_backend) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON:
    case AEMI_MLKEM_NEON_SHA3:
        aemi_mlkem_ntt_neon(r);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_mlkem_ntt_avx2(r);
        return;
#endif
    default:
        aemi_mlkem_ntt_scalar(r);
        return;
    }
}

void aemi_mlkem_invntt_resolved(int16_t r[256], int resolved_backend) {
    switch (resolved_backend) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON:
    case AEMI_MLKEM_NEON_SHA3:
        aemi_mlkem_invntt_neon(r);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_mlkem_invntt_avx2(r);
        return;
#endif
    default:
        aemi_mlkem_invntt_scalar(r);
        return;
    }
}

void aemi_mlkem_basemul_acc_resolved(
    int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate, int resolved_backend
) {
    switch (resolved_backend) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON:
    case AEMI_MLKEM_NEON_SHA3:
        aemi_mlkem_basemul_acc_neon(out, a, b, accumulate);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_mlkem_basemul_acc_avx2(out, a, b, accumulate);
        return;
#endif
    default:
        aemi_mlkem_basemul_acc_scalar(out, a, b, accumulate);
        return;
    }
}

void aemi_mlkem_poly_reduce(int16_t r[256], int resolved_backend) {
    switch (resolved_backend) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON:
    case AEMI_MLKEM_NEON_SHA3:
        aemi_mlkem_poly_reduce_neon(r);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_mlkem_poly_reduce_avx2(r);
        return;
#endif
    default:
        aemi_mlkem_poly_reduce_scalar(r);
        return;
    }
}

void aemi_mlkem_poly_tomont(int16_t r[256], int resolved_backend) {
    switch (resolved_backend) {
#if defined(__aarch64__)
    case AEMI_MLKEM_NEON:
    case AEMI_MLKEM_NEON_SHA3:
        aemi_mlkem_poly_tomont_neon(r);
        return;
#endif
#if defined(__x86_64__)
    case AEMI_MLKEM_AVX2:
        aemi_mlkem_poly_tomont_avx2(r);
        return;
#endif
    default:
        aemi_mlkem_poly_tomont_scalar(r);
        return;
    }
}

void aemi_mlkem_ntt(int16_t poly[256], int backend) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    aemi_mlkem_ntt_resolved(poly, aemi_mlkem_resolve(backend));
    aemi_cpu_timing_safe_end(token);
}

void aemi_mlkem_invntt(int16_t poly[256], int backend) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    aemi_mlkem_invntt_resolved(poly, aemi_mlkem_resolve(backend));
    aemi_cpu_timing_safe_end(token);
}

void aemi_mlkem_basemul_acc(
    int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate, int backend
) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    aemi_mlkem_basemul_acc_resolved(out, a, b, accumulate, aemi_mlkem_resolve(backend));
    aemi_cpu_timing_safe_end(token);
}

/// `memset` reached through a volatile function pointer so the optimiser cannot eliminate the wipe.
static void *(*const volatile aemi_mlkem_memset)(void *, int, size_t) = memset;

#if defined(__GNUC__) || defined(__clang__)
__attribute__((noinline))
#endif
void aemi_mlkem_wipe(void *ptr, size_t len) {
    if (ptr == NULL || len == 0u) {
        return;
    }
    (void)aemi_mlkem_memset(ptr, 0, len);
    __asm__ __volatile__("" : : "r"(ptr) : "memory");
}

int aemi_mlkem_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint32_t diff = 0u;
    for (size_t i = 0; i < len; i++) {
        diff |= (uint32_t)(a[i] ^ b[i]);
        // Per-iteration barrier prevents the compiler from inserting an early-exit branch.
        __asm__ __volatile__("" : "+r"(diff));
    }
    const int eq = (int)(1u - ((diff | (0u - diff)) >> 31u));
    aemi_cpu_timing_safe_end(token);
    return eq;
}

void aemi_mlkem_cmov(uint8_t *dst, const uint8_t *src, size_t len, uint8_t cond) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    // Convert any nonzero `cond` into mask 0xFF, or 0x00 if zero, without branching.
    uint32_t c = (uint32_t)cond;
    uint32_t mask32 = (uint32_t)(-(int32_t)((c | (0u - c)) >> 31u));
    __asm__ __volatile__("" : "+r"(mask32));
    const uint8_t mask = (uint8_t)mask32;
    for (size_t i = 0; i < len; i++) {
        uint8_t delta = (uint8_t)(mask & (dst[i] ^ src[i]));
        __asm__ __volatile__("" : "+r"(delta));
        dst[i] ^= delta;
    }
    aemi_cpu_timing_safe_end(token);
}
