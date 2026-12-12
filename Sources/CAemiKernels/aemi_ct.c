//
//  aemi_ct.c
//  CAemiKernels
//
//  Compiler-proof constant-time byte comparison (`aemi_ct_memeq`) and memory zeroization
//  (`aemi_secure_zero`). Prevents LLVM `-O` from lowering XOR-accumulate loops into short-circuiting
//  `memcmp` branches (Simon, Chisnall & Anderson, IEEE EuroS&P 2018; Almeida et al., USENIX Sec 2016)
//  or dead-store-eliminating secret wipes before `free`. Zero external libc dependencies so Embedded
//  Swift builds remain strictly freestanding.
//

#include "CAemiKernels.h"

static inline uint8_t ct_barrier_u8(uint8_t x) {
#if defined(__clang__) || defined(__GNUC__)
    __asm__ volatile("" : "+r"(x) : : "memory");
    return x;
#else
    volatile uint8_t v = x;
    return v;
#endif
}

int aemi_ct_memeq(const uint8_t *a, const uint8_t *b, size_t len) {
    if (len == 0) {
        return 1;
    }
    if (a == NULL || b == NULL) {
        return 0;
    }
    uint8_t diff = 0;
    for (size_t i = 0; i < len; i++) {
        diff |= (uint8_t)(a[i] ^ b[i]);
        // Per-iteration compiler barrier prevents LLVM from turning the loop into an early exit.
        diff = ct_barrier_u8(diff);
    }
    // Branchless zero test: `diff == 0` -> 1, `diff != 0` -> 0.
    return (int)(((uint32_t)diff - 1u) >> 31);
}

void aemi_secure_zero(void *buf, size_t len) {
    if (buf == NULL || len == 0) {
        return;
    }
    volatile uint8_t *p = (volatile uint8_t *)buf;
    for (size_t i = 0; i < len; i++) {
        p[i] = 0;
    }
#if defined(__clang__) || defined(__GNUC__)
    __asm__ volatile("" : : "r"(buf) : "memory");
#endif
}
