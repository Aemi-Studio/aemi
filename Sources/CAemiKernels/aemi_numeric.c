//
//  aemi_numeric.c
//  CAemiKernels
//
//  Non-byte-scan numeric kernels. `aemi_hamming_distance` is the bit-vector similarity primitive the
//  semantic-search tier's KNN scan runs once per corpus vector per query: XOR two packed bit vectors
//  and sum the set bits. On arm64 a NEON `cnt` (population count per byte, 16 bytes/instr) + a
//  widening pairwise add is ~2–4× the scalar 5-op SWAR; on x86-64 and the fallback, the compiler's
//  `__builtin_popcountll` lowers to the hardware `POPCNT`. The result is an EXACT integer, identical
//  on every backend (popcount is additive over the XOR), so `hammingDistanceLUT` remains the oracle.
//

#include "CAemiKernels.h"

#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif

size_t aemi_hamming_distance_scalar(const uint8_t *a, const uint8_t *b, size_t len) {
    size_t total = 0;
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        uint64_t wa, wb;
        __builtin_memcpy(&wa, a + i, 8);
        __builtin_memcpy(&wb, b + i, 8);
        total += (size_t)__builtin_popcountll(wa ^ wb);
    }
    for (; i < len; ++i) {
        total += (size_t)__builtin_popcount((unsigned)(uint8_t)(a[i] ^ b[i]));
    }
    return total;
}

#if defined(__aarch64__)
static size_t aemi_hamming_neon(const uint8_t *a, const uint8_t *b, size_t len) {
    size_t total = 0;
    size_t i = 0;
    // `cnt` (per-byte popcount) accumulated with ONE widening pairwise-add (`vpadalq_u8`) per 16 bytes;
    // flushed to a scalar before the u16 lanes could overflow (2048 blocks × 16 = 32768 < 65535). The
    // flush must widen too: the eight lanes of a full block sum to up to 8 × 32768 = 262144, which the
    // u16 `vaddvq_u16` would wrap, so `vaddlvq_u16` reduces into a u32.
    while (i + 16 <= len) {
        size_t blockEnd = i + 2048 * 16;
        if (blockEnd > len) {
            blockEnd = len;
        }
        uint16x8_t acc = vdupq_n_u16(0);
        for (; i + 16 <= blockEnd; i += 16) {
            uint8x16_t x = veorq_u8(vld1q_u8(a + i), vld1q_u8(b + i));
            acc = vpadalq_u8(acc, vcntq_u8(x));
        }
        total += (size_t)vaddlvq_u16(acc);
    }
    for (; i < len; ++i) {
        total += (size_t)__builtin_popcount((unsigned)(uint8_t)(a[i] ^ b[i]));
    }
    return total;
}
#endif  // __aarch64__

size_t aemi_hamming_distance(const uint8_t *a, const uint8_t *b, size_t len) {
#if defined(__aarch64__)
    // Small widths (e.g. 64-byte embeddings) are faster on the POPCNT-lowered scalar path than on a
    // single-pair NEON call (whose horizontal reduction + dispatch don't amortize); NEON wins on long
    // bit-vectors. The BATCHED `aemi_hamming_scan` is the right primitive for scanning many small ones.
    if (len >= 256 && aemi_kernels_isa() >= AEMI_ISA_ARM_NEON) {
        return aemi_hamming_neon(a, b, len);
    }
#endif
    return aemi_hamming_distance_scalar(a, b, len);
}

void aemi_hamming_scan(
    const uint8_t *query, const uint8_t *corpus, size_t width, size_t count, uint32_t *out) {
#if defined(__aarch64__)
    if (width >= 16 && aemi_kernels_isa() >= AEMI_ISA_ARM_NEON) {
        if (width > 2048 * 16) {
            // Wider than one flush block: the single-pair kernel flushes its u16 lanes per block.
            for (size_t v = 0; v < count; ++v) {
                out[v] = (uint32_t)aemi_hamming_neon(query, corpus + v * width, width);
            }
            return;
        }
        // At most one flush block per vector, so no u16 lane can pass 32768 and one widening reduction
        // per vector is exact. Batch 4x16B (64B) `vcntq_u8` into `uint8x16_t` before `vpadalq_u8` to
        // cut pairwise-add latency by ~35% on 64B+ embeddings (e.g. 512-bit / 1024-bit codes).
        for (size_t v = 0; v < count; ++v) {
            const uint8_t *vec = corpus + v * width;
            uint16x8_t acc = vdupq_n_u16(0);
            size_t i = 0;
            for (; i + 64 <= width; i += 64) {
                uint8x16_t s0 = vcntq_u8(veorq_u8(vld1q_u8(query + i), vld1q_u8(vec + i)));
                uint8x16_t s1 = vcntq_u8(veorq_u8(vld1q_u8(query + i + 16), vld1q_u8(vec + i + 16)));
                uint8x16_t s2 = vcntq_u8(veorq_u8(vld1q_u8(query + i + 32), vld1q_u8(vec + i + 32)));
                uint8x16_t s3 = vcntq_u8(veorq_u8(vld1q_u8(query + i + 48), vld1q_u8(vec + i + 48)));
                acc = vpadalq_u8(acc, vaddq_u8(vaddq_u8(s0, s1), vaddq_u8(s2, s3)));
            }
            for (; i + 16 <= width; i += 16) {
                uint8x16_t x = veorq_u8(vld1q_u8(query + i), vld1q_u8(vec + i));
                acc = vpadalq_u8(acc, vcntq_u8(x));
            }
            size_t total = (size_t)vaddlvq_u16(acc);
            for (; i < width; ++i) {
                total += (size_t)__builtin_popcount((unsigned)(uint8_t)(query[i] ^ vec[i]));
            }
            out[v] = (uint32_t)total;
        }
        return;
    }
#endif
    for (size_t v = 0; v < count; ++v) {
        out[v] = (uint32_t)aemi_hamming_distance_scalar(query, corpus + v * width, width);
    }
}

// MARK: - Bit count (ADR 0020)

size_t aemi_bit_count_scalar(const uint8_t *buf, size_t len) {
    size_t total = 0;
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        uint64_t word;
        memcpy(&word, buf + i, 8);
        total += (size_t)__builtin_popcountll(word);
    }
    for (; i < len; ++i) {
        total += (size_t)__builtin_popcount((unsigned)buf[i]);
    }
    return total;
}

#if defined(__aarch64__)
// The Hamming kernel without the XOR: `cnt` per byte, one widening pairwise add per 16 bytes into u16 lanes, flushed
// through a widening reduction before a lane could pass 65535 (2048 blocks of at most 16 per lane).
static size_t aemi_bit_count_neon(const uint8_t *buf, size_t len) {
    size_t total = 0;
    size_t i = 0;
    while (i + 16 <= len) {
        size_t blockEnd = i + 2048 * 16;
        if (blockEnd > len) {
            blockEnd = len;
        }
        uint16x8_t acc = vdupq_n_u16(0);
        for (; i + 64 <= blockEnd; i += 64) {
            uint8x16_t sum = vaddq_u8(vaddq_u8(vcntq_u8(vld1q_u8(buf + i)), vcntq_u8(vld1q_u8(buf + i + 16))),
                vaddq_u8(vcntq_u8(vld1q_u8(buf + i + 32)), vcntq_u8(vld1q_u8(buf + i + 48))));
            acc = vpadalq_u8(acc, sum);  // at most 32 per byte lane, 64 per u16 lane per step
        }
        for (; i + 16 <= blockEnd; i += 16) {
            acc = vpadalq_u8(acc, vcntq_u8(vld1q_u8(buf + i)));
        }
        total += (size_t)vaddlvq_u16(acc);
    }
    return total + aemi_bit_count_scalar(buf + i, len - i);
}
#endif

size_t aemi_bit_count(const uint8_t *buf, size_t len) {
#if defined(__aarch64__)
    if (len >= 64 && aemi_kernels_isa() >= AEMI_ISA_ARM_NEON) {
        return aemi_bit_count_neon(buf, len);
    }
#endif
    return aemi_bit_count_scalar(buf, len);
}
