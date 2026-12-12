//
//  aemi_crc32.c
//  CAemiKernels
//
//  IEEE 802.3 / ISO-HDLC / gzip CRC-32 (RFC 1952 §8; reflected polynomial 0xEDB88320), raw update.
//  Promoted from g-cqd/HTTP (`CCRC32`) into `CAemiKernels` alongside `aemi_crc32c.c`:
//    • arm64: ARMv8 CRC32 instructions (`__crc32d`/`__crc32w`/`__crc32h`/`__crc32b`).
//    • x86-64 / i686: CPUID-dispatched PCLMULQDQ 4-way 128-bit folding + Barrett reduction.
//    • portable fallback & oracle: slicing-by-8 lookup tables (initialized once via pthread_once).
//  Raw update contract matches `aemi_crc32c_update`: caller supplies initial state (e.g. 0xFFFFFFFFu)
//  and performs final inversion (^ 0xFFFFFFFFu).
//

#include "CAemiKernels.h"

#include <pthread.h>
#include <string.h>

// MARK: - Portable slicing-by-8 table

static uint32_t kIEEE[8][256];
static pthread_once_t kIEEEOnce = PTHREAD_ONCE_INIT;

static void build_ieee_tables(void) {
    for (int n = 0; n < 256; ++n) {
        uint32_t c = (uint32_t)n;
        for (int k = 0; k < 8; ++k) {
            c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
        }
        kIEEE[0][n] = c;
    }
    for (int n = 0; n < 256; ++n) {
        uint32_t c = kIEEE[0][n];
        for (int k = 1; k < 8; ++k) {
            c = kIEEE[0][c & 0xFFu] ^ (c >> 8);
            kIEEE[k][n] = c;
        }
    }
}

static inline uint32_t ieee_load_le32(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

uint32_t aemi_crc32_ieee_update_scalar(uint32_t crc, const uint8_t *buf, size_t len) {
    pthread_once(&kIEEEOnce, build_ieee_tables);
    while (len >= 8) {
        crc ^= ieee_load_le32(buf);
        uint32_t hi = ieee_load_le32(buf + 4);
        crc = kIEEE[7][crc & 0xFFu] ^ kIEEE[6][(crc >> 8) & 0xFFu]
            ^ kIEEE[5][(crc >> 16) & 0xFFu] ^ kIEEE[4][(crc >> 24) & 0xFFu]
            ^ kIEEE[3][hi & 0xFFu] ^ kIEEE[2][(hi >> 8) & 0xFFu]
            ^ kIEEE[1][(hi >> 16) & 0xFFu] ^ kIEEE[0][(hi >> 24) & 0xFFu];
        buf += 8;
        len -= 8;
    }
    while (len--) {
        crc = kIEEE[0][(crc ^ *buf++) & 0xFFu] ^ (crc >> 8);
    }
    return crc;
}

// MARK: - ARMv8 CRC32 (8-way PMULL + 3-stream __crc32d + SHA3 eor3 hybrid, matching aemi_crc32c.c)

#if defined(__aarch64__)
#include <arm_acle.h>
#include <arm_neon.h>

__attribute__((target("+crc"), always_inline)) static inline uint32_t crc32_ieee_arm_words(
    uint32_t crc, const uint8_t *buf, size_t len) {
    while (len >= 8) {
        uint64_t v;
        memcpy(&v, buf, 8);
        crc = __crc32d(crc, v);
        buf += 8;
        len -= 8;
    }
    if (len & 4) {
        uint32_t v;
        memcpy(&v, buf, 4);
        crc = __crc32w(crc, v);
        buf += 4;
    }
    if (len & 2) {
        uint16_t v;
        memcpy(&v, buf, 2);
        crc = __crc32h(crc, v);
        buf += 2;
    }
    if (len & 1) {
        crc = __crc32b(crc, *buf);
    }
    return crc;
}

#if defined(__ARM_FEATURE_SHA3)
__attribute__((target("+aes+sha3"), always_inline)) static inline uint64x2_t crc32_ieee_fold(
    uint64x2_t a, uint64x2_t next, poly64_t k0, poly64_t k1) {
    const uint64x2_t lo = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(a, 0), k0));
    const uint64x2_t hi = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(a, 1), k1));
    return veor3q_u64(next, lo, hi);
}
#else
__attribute__((target("+aes"), always_inline)) static inline uint64x2_t crc32_ieee_fold(
    uint64x2_t a, uint64x2_t next, poly64_t k0, poly64_t k1) {
    const uint64x2_t lo = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(a, 0), k0));
    const uint64x2_t hi = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(a, 1), k1));
    return veorq_u64(veorq_u64(next, lo), hi);
}
#endif

// Exact IEEE 802.3 (0xEDB88320) bit-reflected GF(2) fold & shift constants:
//   16B fold:  x^(8*16+31) = 0xae689191, x^(8*16-33) = 0xccaa009e
//   128B fold: x^(8*128+31) = 0x33fff533, x^(8*128-33) = 0x910eeec1
//   384B/768B/1152B/4096B shifts: 0xd31343ea, 0x1d6708a0, 0xdb3839f3, 0x68c0a2c5
__attribute__((target("+aes"), always_inline)) static inline uint64x2_t crc32_ieee_merge8(
    uint64x2_t a0, uint64x2_t a1, uint64x2_t a2, uint64x2_t a3,
    uint64x2_t a4, uint64x2_t a5, uint64x2_t a6, uint64x2_t a7) {
    const poly64_t m0 = 0xae689191u, m1 = 0xccaa009eu;
    uint64x2_t merged = crc32_ieee_fold(a0, a1, m0, m1);
    merged = crc32_ieee_fold(merged, a2, m0, m1);
    merged = crc32_ieee_fold(merged, a3, m0, m1);
    merged = crc32_ieee_fold(merged, a4, m0, m1);
    merged = crc32_ieee_fold(merged, a5, m0, m1);
    merged = crc32_ieee_fold(merged, a6, m0, m1);
    return crc32_ieee_fold(merged, a7, m0, m1);
}

#define IEEE_LOAD(n) vreinterpretq_u64_u8(vld1q_u8(buf + 16 * (n)))

__attribute__((target("+crc+aes"))) static uint32_t crc32_ieee_fold8(uint32_t crc, const uint8_t *buf, size_t len) {
    const poly64_t k0 = 0x33fff533u, k1 = 0x910eeec1u;
    uint64x2_t a0 = veorq_u64(IEEE_LOAD(0), vsetq_lane_u64((uint64_t)crc, vdupq_n_u64(0), 0));
    uint64x2_t a1 = IEEE_LOAD(1), a2 = IEEE_LOAD(2), a3 = IEEE_LOAD(3), a4 = IEEE_LOAD(4), a5 = IEEE_LOAD(5);
    uint64x2_t a6 = IEEE_LOAD(6), a7 = IEEE_LOAD(7);
    buf += 128;
    len -= 128;
    for (; len >= 128; buf += 128, len -= 128) {
        a0 = crc32_ieee_fold(a0, IEEE_LOAD(0), k0, k1);
        a1 = crc32_ieee_fold(a1, IEEE_LOAD(1), k0, k1);
        a2 = crc32_ieee_fold(a2, IEEE_LOAD(2), k0, k1);
        a3 = crc32_ieee_fold(a3, IEEE_LOAD(3), k0, k1);
        a4 = crc32_ieee_fold(a4, IEEE_LOAD(4), k0, k1);
        a5 = crc32_ieee_fold(a5, IEEE_LOAD(5), k0, k1);
        a6 = crc32_ieee_fold(a6, IEEE_LOAD(6), k0, k1);
        a7 = crc32_ieee_fold(a7, IEEE_LOAD(7), k0, k1);
    }
    const uint64x2_t merged = crc32_ieee_merge8(a0, a1, a2, a3, a4, a5, a6, a7);
    uint32_t folded = __crc32d(0, vgetq_lane_u64(merged, 0));
    folded = __crc32d(folded, vgetq_lane_u64(merged, 1));
    return crc32_ieee_arm_words(folded, buf, len);
}

__attribute__((target("+crc+aes"), always_inline)) static inline uint64_t crc32_ieee_clmul32(uint32_t a, uint32_t k) {
    return vgetq_lane_u64(vreinterpretq_u64_p128(vmull_p64((poly64_t)a, (poly64_t)k)), 0);
}

#define IEEE_HYBRID_4K_ITERS 23
#define IEEE_HYBRID_4K_EXTRA 2

__attribute__((target("+crc+aes"), always_inline)) static inline uint32_t crc32_ieee_hybrid_chunk(
    uint32_t crc, const uint8_t *buf) {
    const size_t stream = 16 * IEEE_HYBRID_4K_ITERS + 8 * IEEE_HYBRID_4K_EXTRA;
    const uint8_t *s0 = buf + 128 * IEEE_HYBRID_4K_ITERS, *s1 = s0 + stream, *s2 = s1 + stream;
    const poly64_t f0 = 0x33fff533u, f1 = 0x910eeec1u;
    uint32_t c0 = 0, c1 = 0, c2 = 0;
    uint64x2_t a0 = veorq_u64(IEEE_LOAD(0), vsetq_lane_u64((uint64_t)crc, vdupq_n_u64(0), 0));
    uint64x2_t a1 = IEEE_LOAD(1), a2 = IEEE_LOAD(2), a3 = IEEE_LOAD(3), a4 = IEEE_LOAD(4), a5 = IEEE_LOAD(5);
    uint64x2_t a6 = IEEE_LOAD(6), a7 = IEEE_LOAD(7);
    buf += 128;
    for (size_t i = 1; i < IEEE_HYBRID_4K_ITERS; ++i, buf += 128, s0 += 16, s1 += 16, s2 += 16) {
        uint64_t w0, w1, w2, w3, w4, w5;
        memcpy(&w0, s0, 8); memcpy(&w1, s0 + 8, 8);
        memcpy(&w2, s1, 8); memcpy(&w3, s1 + 8, 8);
        memcpy(&w4, s2, 8); memcpy(&w5, s2 + 8, 8);
        c0 = __crc32d(c0, w0);
        c1 = __crc32d(c1, w2);
        c2 = __crc32d(c2, w4);
        a0 = crc32_ieee_fold(a0, IEEE_LOAD(0), f0, f1);
        a1 = crc32_ieee_fold(a1, IEEE_LOAD(1), f0, f1);
        a2 = crc32_ieee_fold(a2, IEEE_LOAD(2), f0, f1);
        a3 = crc32_ieee_fold(a3, IEEE_LOAD(3), f0, f1);
        c0 = __crc32d(c0, w1);
        c1 = __crc32d(c1, w3);
        c2 = __crc32d(c2, w5);
        a4 = crc32_ieee_fold(a4, IEEE_LOAD(4), f0, f1);
        a5 = crc32_ieee_fold(a5, IEEE_LOAD(5), f0, f1);
        a6 = crc32_ieee_fold(a6, IEEE_LOAD(6), f0, f1);
        a7 = crc32_ieee_fold(a7, IEEE_LOAD(7), f0, f1);
    }
    for (size_t i = 0; i < 2 + IEEE_HYBRID_4K_EXTRA; ++i, s0 += 8, s1 += 8, s2 += 8) {
        uint64_t x, y, z;
        memcpy(&x, s0, 8); memcpy(&y, s1, 8); memcpy(&z, s2, 8);
        c0 = __crc32d(c0, x);
        c1 = __crc32d(c1, y);
        c2 = __crc32d(c2, z);
    }
    const uint64x2_t merged = crc32_ieee_merge8(a0, a1, a2, a3, a4, a5, a6, a7);
    uint32_t v = __crc32d(0, vgetq_lane_u64(merged, 0));
    v = __crc32d(v, vgetq_lane_u64(merged, 1));
    return __crc32d(0, crc32_ieee_clmul32(v, 0xdb3839f3u) ^ crc32_ieee_clmul32(c0, 0x1d6708a0u) ^ crc32_ieee_clmul32(c1, 0xd31343eau)) ^ c2;
}

__attribute__((target("+crc+aes"))) static uint32_t crc32_ieee_hybrid(uint32_t crc, const uint8_t *buf, size_t len) {
    for (; len >= 4096; buf += 4096, len -= 4096) {
        const uint32_t chunk = crc32_ieee_hybrid_chunk(0, buf);
        crc = __crc32d(0, crc32_ieee_clmul32(crc, 0x68c0a2c5u)) ^ chunk;
    }
    return len >= 256 ? crc32_ieee_fold8(crc, buf, len) : crc32_ieee_arm_words(crc, buf, len);
}

#if !(defined(__ARM_FEATURE_CRC32) && defined(__ARM_FEATURE_AES))
__attribute__((target("+crc"))) static uint32_t crc32_ieee_arm_words_call(uint32_t crc, const uint8_t *buf, size_t len) {
    return crc32_ieee_arm_words(crc, buf, len);
}
#endif

static uint32_t crc32_ieee_arm_fold(uint32_t crc, const uint8_t *buf, size_t len) {
#if defined(__ARM_FEATURE_CRC32) && defined(__ARM_FEATURE_AES)
    if (len < 256) {
        return crc32_ieee_arm_words(crc, buf, len);
    }
    return len >= 4096 ? crc32_ieee_hybrid(crc, buf, len) : crc32_ieee_fold8(crc, buf, len);
#else
    if (aemi_kernels_has_crc32_pmull()) {
        return len >= 4096 ? crc32_ieee_hybrid(crc, buf, len)
            : len >= 256 ? crc32_ieee_fold8(crc, buf, len)
            : crc32_ieee_arm_words_call(crc, buf, len);
    }
    return aemi_crc32_ieee_update_scalar(crc, buf, len);
#endif
}
#undef IEEE_LOAD
#endif

// MARK: - x86 PCLMULQDQ folding

#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>
#include <immintrin.h>

static int kIEEEHasPCLMUL = 0;
static pthread_once_t kIEEECPUIDOnce = PTHREAD_ONCE_INIT;

static void detect_ieee_x86_features(void) {
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) == 0) {
        return;
    }
    kIEEEHasPCLMUL = ((ecx & (1u << 1)) != 0) && ((edx & (1u << 26)) != 0);
}

static int ieee_x86_has_pclmul(void) {
    pthread_once(&kIEEECPUIDOnce, detect_ieee_x86_features);
    return kIEEEHasPCLMUL;
}

static const uint64_t kFoldBy4[2] __attribute__((aligned(16))) = {
    0x0154442BD4ULL,
    0x01C6E41596ULL,
};
static const uint64_t kFoldBy1[2] __attribute__((aligned(16))) = {
    0x01751997D0ULL,
    0x00CCAA009EULL,
};
static const uint64_t kFold64[2] __attribute__((aligned(16))) = {
    0x0163CD6124ULL,
    0,
};
static const uint64_t kBarrett[2] __attribute__((aligned(16))) = {
    0x01DB710641ULL,
    0x01F7011641ULL,
};

__attribute__((always_inline, target("sse2,pclmul")))
static inline __m128i ieee_fold_step(__m128i x, __m128i next, __m128i k) {
    __m128i lo = _mm_clmulepi64_si128(x, k, 0x00);
    __m128i hi = _mm_clmulepi64_si128(x, k, 0x11);
    return _mm_xor_si128(_mm_xor_si128(lo, hi), next);
}

__attribute__((target("sse2,pclmul")))
static uint32_t crc32_ieee_pclmul_fold(uint32_t crc, const uint8_t *buf, size_t len) {
    const __m128i k4 = _mm_load_si128((const __m128i *)(const void *)kFoldBy4);
    const __m128i k1 = _mm_load_si128((const __m128i *)(const void *)kFoldBy1);
    __m128i x1 = _mm_loadu_si128((const __m128i *)(const void *)(buf + 0));
    __m128i x2 = _mm_loadu_si128((const __m128i *)(const void *)(buf + 16));
    __m128i x3 = _mm_loadu_si128((const __m128i *)(const void *)(buf + 32));
    __m128i x4 = _mm_loadu_si128((const __m128i *)(const void *)(buf + 48));
    x1 = _mm_xor_si128(x1, _mm_cvtsi32_si128((int)crc));
    buf += 64;
    len -= 64;
    while (len >= 64) {
        x1 = ieee_fold_step(x1, _mm_loadu_si128((const __m128i *)(const void *)(buf + 0)), k4);
        x2 = ieee_fold_step(x2, _mm_loadu_si128((const __m128i *)(const void *)(buf + 16)), k4);
        x3 = ieee_fold_step(x3, _mm_loadu_si128((const __m128i *)(const void *)(buf + 32)), k4);
        x4 = ieee_fold_step(x4, _mm_loadu_si128((const __m128i *)(const void *)(buf + 48)), k4);
        buf += 64;
        len -= 64;
    }
    x1 = ieee_fold_step(x1, x2, k1);
    x1 = ieee_fold_step(x1, x3, k1);
    x1 = ieee_fold_step(x1, x4, k1);
    while (len >= 16) {
        x1 = ieee_fold_step(x1, _mm_loadu_si128((const __m128i *)(const void *)buf), k1);
        buf += 16;
        len -= 16;
    }
    __m128i t = _mm_clmulepi64_si128(x1, k1, 0x10);
    x1 = _mm_xor_si128(_mm_srli_si128(x1, 8), t);
    const __m128i mask32 = _mm_set_epi32(0, 0, 0, -1);
    const __m128i k5 = _mm_load_si128((const __m128i *)(const void *)kFold64);
    t = _mm_srli_si128(x1, 4);
    x1 = _mm_and_si128(x1, mask32);
    x1 = _mm_clmulepi64_si128(x1, k5, 0x00);
    x1 = _mm_xor_si128(x1, t);
    const __m128i br = _mm_load_si128((const __m128i *)(const void *)kBarrett);
    t = _mm_and_si128(x1, mask32);
    t = _mm_clmulepi64_si128(t, br, 0x10);
    t = _mm_and_si128(t, mask32);
    t = _mm_clmulepi64_si128(t, br, 0x00);
    x1 = _mm_xor_si128(x1, t);
    return (uint32_t)_mm_cvtsi128_si32(_mm_srli_si128(x1, 4));
}

static uint32_t crc32_ieee_x86_fold(uint32_t crc, const uint8_t *buf, size_t len) {
    if (len >= 64 && ieee_x86_has_pclmul()) {
        size_t vector_len = len & ~(size_t)15;
        crc = crc32_ieee_pclmul_fold(crc, buf, vector_len);
        buf += vector_len;
        len -= vector_len;
    }
    return aemi_crc32_ieee_update_scalar(crc, buf, len);
}
#endif

uint32_t aemi_crc32_ieee_update(uint32_t crc, const uint8_t *buf, size_t len) {
    if (buf == NULL || len == 0) {
        return crc;
    }
#if defined(__aarch64__)
    return crc32_ieee_arm_fold(crc, buf, len);
#elif defined(__x86_64__) || defined(__i386__)
    return crc32_ieee_x86_fold(crc, buf, len);
#else
    return aemi_crc32_ieee_update_scalar(crc, buf, len);
#endif
}

// MARK: - 4-byte repeating XOR mask (RFC 6455 WebSocket masking, NEON / SSE2 / scalar)

void aemi_xor_mask4_scalar(uint8_t *buf, size_t len, const uint8_t mask[4]) {
    if (buf == NULL || len == 0) {
        return;
    }
    for (size_t i = 0; i < len; ++i) {
        buf[i] ^= mask[i & 3u];
    }
}

void aemi_xor_mask4(uint8_t *buf, size_t len, const uint8_t mask[4]) {
    if (buf == NULL || len == 0) {
        return;
    }
    uint32_t m32;
    memcpy(&m32, mask, 4);
#if defined(__aarch64__)
    if (len >= 16) {
        uint8x16_t vm = vreinterpretq_u8_u32(vdupq_n_u32(m32));
        while (len >= 64) {
            uint8x16_t v0 = veorq_u8(vld1q_u8(buf + 0), vm);
            uint8x16_t v1 = veorq_u8(vld1q_u8(buf + 16), vm);
            uint8x16_t v2 = veorq_u8(vld1q_u8(buf + 32), vm);
            uint8x16_t v3 = veorq_u8(vld1q_u8(buf + 48), vm);
            vst1q_u8(buf + 0, v0);
            vst1q_u8(buf + 16, v1);
            vst1q_u8(buf + 32, v2);
            vst1q_u8(buf + 48, v3);
            buf += 64;
            len -= 64;
        }
        while (len >= 16) {
            vst1q_u8(buf, veorq_u8(vld1q_u8(buf), vm));
            buf += 16;
            len -= 16;
        }
    }
#elif defined(__x86_64__) || defined(__i386__)
    if (len >= 16) {
        __m128i vm = _mm_set1_epi32((int)m32);
        while (len >= 64) {
            _mm_storeu_si128((__m128i *)(void *)(buf + 0), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(buf + 0)), vm));
            _mm_storeu_si128((__m128i *)(void *)(buf + 16), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(buf + 16)), vm));
            _mm_storeu_si128((__m128i *)(void *)(buf + 32), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(buf + 32)), vm));
            _mm_storeu_si128((__m128i *)(void *)(buf + 48), _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(buf + 48)), vm));
            buf += 64;
            len -= 64;
        }
        while (len >= 16) {
            _mm_storeu_si128((__m128i *)(void *)buf, _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)buf), vm));
            buf += 16;
            len -= 16;
        }
    }
#endif
    while (len >= 4) {
        uint32_t w;
        memcpy(&w, buf, 4);
        w ^= m32;
        memcpy(buf, &w, 4);
        buf += 4;
        len -= 4;
    }
    for (size_t i = 0; i < len; ++i) {
        buf[i] ^= mask[i];
    }
}

// MARK: - Buffer XOR accumulate (`dst[i] ^= src[i]`, NEON / SSE2 / scalar, 64 B/iter)

void aemi_xor_accumulate_scalar(uint8_t *dst, const uint8_t *src, size_t len) {
    if (dst == NULL || src == NULL || len == 0) {
        return;
    }
    for (size_t i = 0; i < len; ++i) {
        dst[i] ^= src[i];
    }
}

void aemi_xor_accumulate(uint8_t *dst, const uint8_t *src, size_t len) {
    if (dst == NULL || src == NULL || len == 0) {
        return;
    }
#if defined(__aarch64__)
    while (len >= 64) {
        uint8x16_t d0 = veorq_u8(vld1q_u8(dst + 0), vld1q_u8(src + 0));
        uint8x16_t d1 = veorq_u8(vld1q_u8(dst + 16), vld1q_u8(src + 16));
        uint8x16_t d2 = veorq_u8(vld1q_u8(dst + 32), vld1q_u8(src + 32));
        uint8x16_t d3 = veorq_u8(vld1q_u8(dst + 48), vld1q_u8(src + 48));
        vst1q_u8(dst + 0, d0);
        vst1q_u8(dst + 16, d1);
        vst1q_u8(dst + 32, d2);
        vst1q_u8(dst + 48, d3);
        dst += 64;
        src += 64;
        len -= 64;
    }
    while (len >= 16) {
        vst1q_u8(dst, veorq_u8(vld1q_u8(dst), vld1q_u8(src)));
        dst += 16;
        src += 16;
        len -= 16;
    }
#elif defined(__x86_64__) || defined(__i386__)
    while (len >= 64) {
        _mm_storeu_si128(
            (__m128i *)(void *)(dst + 0),
            _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(dst + 0)),
                          _mm_loadu_si128((const __m128i *)(const void *)(src + 0))));
        _mm_storeu_si128(
            (__m128i *)(void *)(dst + 16),
            _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(dst + 16)),
                          _mm_loadu_si128((const __m128i *)(const void *)(src + 16))));
        _mm_storeu_si128(
            (__m128i *)(void *)(dst + 32),
            _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(dst + 32)),
                          _mm_loadu_si128((const __m128i *)(const void *)(src + 32))));
        _mm_storeu_si128(
            (__m128i *)(void *)(dst + 48),
            _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(dst + 48)),
                          _mm_loadu_si128((const __m128i *)(const void *)(src + 48))));
        dst += 64;
        src += 64;
        len -= 64;
    }
    while (len >= 16) {
        _mm_storeu_si128(
            (__m128i *)(void *)dst,
            _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)dst),
                          _mm_loadu_si128((const __m128i *)(const void *)src)));
        dst += 16;
        src += 16;
        len -= 16;
    }
#endif
    while (len >= 8) {
        uint64_t d, s;
        memcpy(&d, dst, 8);
        memcpy(&s, src, 8);
        d ^= s;
        memcpy(dst, &d, 8);
        dst += 8;
        src += 8;
        len -= 8;
    }
    for (size_t i = 0; i < len; ++i) {
        dst[i] ^= src[i];
    }
}
