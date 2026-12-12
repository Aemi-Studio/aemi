//
//  aemi_hash.c
//  CAemiKernels
//
//  16-way SwissTable SIMD control-byte matching (`aemi_swiss_match16` & `aemi_swiss_match_empty16`):
//  probes 16 control bytes simultaneously with NEON (`vceqq_u8` + `vshrn_n_u16` nibble mask) or
//  x86-64 SSE2 (`_mm_cmpeq_epi8` + `_mm_movemask_epi8`), returning a 16-bit bitmask where bit `i`
//  is 1 iff `ctrl[i] == needle`. Libc-free / Embedded-Swift clean.
//

#include "CAemiKernels.h"

#include <stddef.h>
#include <stdint.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <emmintrin.h>
#endif

uint16_t aemi_swiss_match16_scalar(const uint8_t ctrl[16], uint8_t tag) {
    uint16_t mask = 0;
    for (unsigned i = 0; i < 16u; ++i) {
        if (ctrl[i] == tag) {
            mask |= (uint16_t)(1u << i);
        }
    }
    return mask;
}

uint16_t aemi_swiss_match16(const uint8_t ctrl[16], uint8_t tag) {
#if defined(__aarch64__)
    const uint8x16_t c = vld1q_u8(ctrl);
    const uint8x16_t eq = vceqq_u8(c, vdupq_n_u8(tag));
    const uint8x16_t bits = {0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
                             0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80};
    const uint8x16_t masked = vandq_u8(eq, bits);
    const uint8x8_t lo = vget_low_u8(masked);
    const uint8x8_t hi = vget_high_u8(masked);
    return (uint16_t)((unsigned)vaddv_u8(lo) | ((unsigned)vaddv_u8(hi) << 8));
#elif defined(__x86_64__)
    const __m128i c = _mm_loadu_si128((const __m128i *)(const void *)ctrl);
    const __m128i eq = _mm_cmpeq_epi8(c, _mm_set1_epi8((char)tag));
    return (uint16_t)_mm_movemask_epi8(eq);
#else
    return aemi_swiss_match16_scalar(ctrl, tag);
#endif
}
