//
//  aemi_turboquant.c
//  CAemiKernels
//
//  Portable, libc-free SIMD kernels for TurboQuant / Extended RaBitQ vector quantization:
//    - Bit-exact radix-8/4/2 Walsh-Hadamard block transform (NEON / AVX2 / scalar)
//    - Bounds-checked permute + scale/sign gather
//    - Sequential <-> vm8 blocked layout conversion (32-vector blocks, 256-byte vm8 units)
//    - 4-bit & 2-bit nibble-LUT scoring (NEON vqtbl1q_u8 / AVX2 vpshufb / scalar) with u64 mask skip
//    - 4-bit ARMv8.6 i8mm SMMLA scoring (vqtbl1q_s8 + vmmlaq_s32, zero ZIP/transpose)
//    - 1-bit MSB sign-plane fast scanner with u64 mask block skip
//    - Exact float32 shortlist rescorer
//

#include "CAemiKernels.h"

#include <CAemiCPU.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

#define AEMI_TQ_BLOCK 32u
#define AEMI_TQ_VM8_UNIT 256u
#define AEMI_TQ_FLUSH_EVERY 128u

static inline int aemi_tq_mask_block32_any(const uint64_t *mask, size_t block_idx) {
    if (mask == NULL) {
        return 1;
    }
    const uint64_t word = mask[block_idx >> 1];
    const uint32_t half = (uint32_t)((block_idx & 1u) == 0u ? (word & 0xFFFFFFFFULL) : (word >> 32));
    return half != 0u;
}

static inline int aemi_tq_mask_allows(const uint64_t *mask, size_t vec_idx) {
    if (mask == NULL) {
        return 1;
    }
    return ((mask[vec_idx >> 6] >> (vec_idx & 63u)) & 1ULL) != 0ULL;
}

int aemi_tq_has_i8mm(void) {
#if defined(__aarch64__)
    return aemi_cpu_has(AEMI_CPU_I8MM) ? 1 : 0;
#else
    return 0;
#endif
}

// MARK: - Bit-exact Walsh-Hadamard block transform

void aemi_wht_block_f32_scalar(float *data, size_t block, float inv_sqrt_block) {
    if (data == NULL || block < 8u || (block & (block - 1u)) != 0u) {
        return;
    }
    for (size_t len = 1u; len < block; len <<= 1u) {
        for (size_t i = 0u; i < block; i += 2u * len) {
            for (size_t j = i; j < i + len; ++j) {
                const float a = data[j];
                const float b = data[j + len];
                data[j] = a + b;
                data[j + len] = a - b;
            }
        }
    }
    for (size_t i = 0u; i < block; ++i) {
        data[i] *= inv_sqrt_block;
    }
}

#if defined(__aarch64__)
static void aemi_wht_block_f32_neon(float *p, size_t block, float inv_sqrt_block) {
    // Stages len=1 and len=2 fused in registers (identical IEEE-754 roundings to scalar).
    for (size_t j = 0u; j < block; j += 8u) {
        float32x4x2_t ab = vld2q_f32(p + j);
        float32x4_t s1 = vaddq_f32(ab.val[0], ab.val[1]);
        float32x4_t d1 = vsubq_f32(ab.val[0], ab.val[1]);
        float32x4_t s_even = vtrn1q_f32(s1, d1);
        float32x4_t s_odd = vtrn2q_f32(s1, d1);
        float32x4_t sum2 = vaddq_f32(s_even, s_odd);
        float32x4_t dif2 = vsubq_f32(s_even, s_odd);
        vst1q_f32(p + j, vcombine_f32(vget_low_f32(sum2), vget_low_f32(dif2)));
        vst1q_f32(p + j + 4u, vcombine_f32(vget_high_f32(sum2), vget_high_f32(dif2)));
    }
    // Stages len >= 4: radix-8 (3 stages per memory pass), then radix-4 / radix-2 tails.
    size_t len = 4u;
    while (4u * len < block) {
        const size_t oct = 8u * len;
        for (size_t i = 0u; i < block; i += oct) {
            for (size_t j = i; j < i + len; j += 4u) {
                float32x4_t a = vld1q_f32(p + j);
                float32x4_t b = vld1q_f32(p + j + len);
                float32x4_t c = vld1q_f32(p + j + 2u * len);
                float32x4_t d = vld1q_f32(p + j + 3u * len);
                float32x4_t e = vld1q_f32(p + j + 4u * len);
                float32x4_t f = vld1q_f32(p + j + 5u * len);
                float32x4_t g = vld1q_f32(p + j + 6u * len);
                float32x4_t h = vld1q_f32(p + j + 7u * len);
                float32x4_t apb = vaddq_f32(a, b), amb = vsubq_f32(a, b);
                float32x4_t cpd = vaddq_f32(c, d), cmd = vsubq_f32(c, d);
                float32x4_t epf = vaddq_f32(e, f), emf = vsubq_f32(e, f);
                float32x4_t gph = vaddq_f32(g, h), gmh = vsubq_f32(g, h);
                float32x4_t s0 = vaddq_f32(apb, cpd), s1 = vaddq_f32(amb, cmd);
                float32x4_t s2 = vsubq_f32(apb, cpd), s3 = vsubq_f32(amb, cmd);
                float32x4_t s4 = vaddq_f32(epf, gph), s5 = vaddq_f32(emf, gmh);
                float32x4_t s6 = vsubq_f32(epf, gph), s7 = vsubq_f32(emf, gmh);
                vst1q_f32(p + j, vaddq_f32(s0, s4));
                vst1q_f32(p + j + len, vaddq_f32(s1, s5));
                vst1q_f32(p + j + 2u * len, vaddq_f32(s2, s6));
                vst1q_f32(p + j + 3u * len, vaddq_f32(s3, s7));
                vst1q_f32(p + j + 4u * len, vsubq_f32(s0, s4));
                vst1q_f32(p + j + 5u * len, vsubq_f32(s1, s5));
                vst1q_f32(p + j + 6u * len, vsubq_f32(s2, s6));
                vst1q_f32(p + j + 7u * len, vsubq_f32(s3, s7));
            }
        }
        len <<= 3u;
    }
    if (2u * len < block) {
        const size_t quad = 4u * len;
        for (size_t i = 0u; i < block; i += quad) {
            for (size_t j = i; j < i + len; j += 4u) {
                float32x4_t a = vld1q_f32(p + j);
                float32x4_t b = vld1q_f32(p + j + len);
                float32x4_t c = vld1q_f32(p + j + 2u * len);
                float32x4_t d = vld1q_f32(p + j + 3u * len);
                float32x4_t apb = vaddq_f32(a, b), amb = vsubq_f32(a, b);
                float32x4_t cpd = vaddq_f32(c, d), cmd = vsubq_f32(c, d);
                vst1q_f32(p + j, vaddq_f32(apb, cpd));
                vst1q_f32(p + j + len, vaddq_f32(amb, cmd));
                vst1q_f32(p + j + 2u * len, vsubq_f32(apb, cpd));
                vst1q_f32(p + j + 3u * len, vsubq_f32(amb, cmd));
            }
        }
        len <<= 2u;
    }
    if (len < block) {
        for (size_t i = 0u; i < block; i += 2u * len) {
            for (size_t j = i; j < i + len; j += 4u) {
                float32x4_t a = vld1q_f32(p + j);
                float32x4_t b = vld1q_f32(p + j + len);
                vst1q_f32(p + j, vaddq_f32(a, b));
                vst1q_f32(p + j + len, vsubq_f32(a, b));
            }
        }
    }
    float32x4_t sv = vdupq_n_f32(inv_sqrt_block);
    for (size_t j = 0u; j < block; j += 4u) {
        vst1q_f32(p + j, vmulq_f32(vld1q_f32(p + j), sv));
    }
}
#endif

#if defined(__x86_64__)
__attribute__((target("avx2")))
static void aemi_wht_block_f32_avx2(float *p, size_t block, float inv_sqrt_block) {
    // Stages len=1, 2, 4 fused into an 8-point Hadamard inside one ymm register.
    for (size_t j = 0u; j < block; j += 8u) {
        __m256 v = _mm256_loadu_ps(p + j);
        __m256 a1 = _mm256_shuffle_ps(v, v, 0xA0);
        __m256 b1 = _mm256_shuffle_ps(v, v, 0xF5);
        __m256 r1 = _mm256_blend_ps(_mm256_add_ps(a1, b1), _mm256_sub_ps(a1, b1), 0xAA);
        __m256 a2 = _mm256_shuffle_ps(r1, r1, 0x44);
        __m256 b2 = _mm256_shuffle_ps(r1, r1, 0xEE);
        __m256 r2 = _mm256_blend_ps(_mm256_add_ps(a2, b2), _mm256_sub_ps(a2, b2), 0xCC);
        __m256 lo = _mm256_permute2f128_ps(r2, r2, 0x00);
        __m256 hi = _mm256_permute2f128_ps(r2, r2, 0x11);
        __m256 r4 = _mm256_blend_ps(_mm256_add_ps(lo, hi), _mm256_sub_ps(lo, hi), 0xF0);
        _mm256_storeu_ps(p + j, r4);
    }
    size_t len = 8u;
    while (4u * len < block) {
        const size_t oct = 8u * len;
        for (size_t i = 0u; i < block; i += oct) {
            for (size_t j = i; j < i + len; j += 8u) {
                __m256 a = _mm256_loadu_ps(p + j), b = _mm256_loadu_ps(p + j + len);
                __m256 c = _mm256_loadu_ps(p + j + 2u * len), d = _mm256_loadu_ps(p + j + 3u * len);
                __m256 e = _mm256_loadu_ps(p + j + 4u * len), f = _mm256_loadu_ps(p + j + 5u * len);
                __m256 g = _mm256_loadu_ps(p + j + 6u * len), h = _mm256_loadu_ps(p + j + 7u * len);
                __m256 apb = _mm256_add_ps(a, b), amb = _mm256_sub_ps(a, b);
                __m256 cpd = _mm256_add_ps(c, d), cmd = _mm256_sub_ps(c, d);
                __m256 epf = _mm256_add_ps(e, f), emf = _mm256_sub_ps(e, f);
                __m256 gph = _mm256_add_ps(g, h), gmh = _mm256_sub_ps(g, h);
                __m256 s0 = _mm256_add_ps(apb, cpd), s1 = _mm256_add_ps(amb, cmd);
                __m256 s2 = _mm256_sub_ps(apb, cpd), s3 = _mm256_sub_ps(amb, cmd);
                __m256 s4 = _mm256_add_ps(epf, gph), s5 = _mm256_add_ps(emf, gmh);
                __m256 s6 = _mm256_sub_ps(epf, gph), s7 = _mm256_sub_ps(emf, gmh);
                _mm256_storeu_ps(p + j, _mm256_add_ps(s0, s4));
                _mm256_storeu_ps(p + j + len, _mm256_add_ps(s1, s5));
                _mm256_storeu_ps(p + j + 2u * len, _mm256_add_ps(s2, s6));
                _mm256_storeu_ps(p + j + 3u * len, _mm256_add_ps(s3, s7));
                _mm256_storeu_ps(p + j + 4u * len, _mm256_sub_ps(s0, s4));
                _mm256_storeu_ps(p + j + 5u * len, _mm256_sub_ps(s1, s5));
                _mm256_storeu_ps(p + j + 6u * len, _mm256_sub_ps(s2, s6));
                _mm256_storeu_ps(p + j + 7u * len, _mm256_sub_ps(s3, s7));
            }
        }
        len <<= 3u;
    }
    if (2u * len < block) {
        const size_t quad = 4u * len;
        for (size_t i = 0u; i < block; i += quad) {
            for (size_t j = i; j < i + len; j += 8u) {
                __m256 a = _mm256_loadu_ps(p + j), b = _mm256_loadu_ps(p + j + len);
                __m256 c = _mm256_loadu_ps(p + j + 2u * len), d = _mm256_loadu_ps(p + j + 3u * len);
                __m256 apb = _mm256_add_ps(a, b), amb = _mm256_sub_ps(a, b);
                __m256 cpd = _mm256_add_ps(c, d), cmd = _mm256_sub_ps(c, d);
                _mm256_storeu_ps(p + j, _mm256_add_ps(apb, cpd));
                _mm256_storeu_ps(p + j + len, _mm256_add_ps(amb, cmd));
                _mm256_storeu_ps(p + j + 2u * len, _mm256_sub_ps(apb, cpd));
                _mm256_storeu_ps(p + j + 3u * len, _mm256_sub_ps(amb, cmd));
            }
        }
        len <<= 2u;
    }
    if (len < block) {
        for (size_t i = 0u; i < block; i += 2u * len) {
            for (size_t j = i; j < i + len; j += 8u) {
                __m256 a = _mm256_loadu_ps(p + j), b = _mm256_loadu_ps(p + j + len);
                _mm256_storeu_ps(p + j, _mm256_add_ps(a, b));
                _mm256_storeu_ps(p + j + len, _mm256_sub_ps(a, b));
            }
        }
    }
    __m256 sv = _mm256_set1_ps(inv_sqrt_block);
    for (size_t j = 0u; j < block; j += 8u) {
        _mm256_storeu_ps(p + j, _mm256_mul_ps(_mm256_loadu_ps(p + j), sv));
    }
}
#endif

void aemi_wht_block_f32(float *data, size_t block, float inv_sqrt_block) {
    if (data == NULL || block < 8u || (block & (block - 1u)) != 0u) {
        return;
    }
#if defined(__aarch64__)
    aemi_wht_block_f32_neon(data, block, inv_sqrt_block);
#elif defined(__x86_64__)
    if (aemi_cpu_has(AEMI_CPU_AVX2)) {
        aemi_wht_block_f32_avx2(data, block, inv_sqrt_block);
        return;
    }
    aemi_wht_block_f32_scalar(data, block, inv_sqrt_block);
#else
    aemi_wht_block_f32_scalar(data, block, inv_sqrt_block);
#endif
}

// MARK: - Bounds-checked permute + scale/sign gather

int aemi_permute_scale_f32_scalar(
    const float *src, const uint32_t *perm, const float *signs, float inv_scale,
    float *dst, size_t len, uint32_t mode
) {
    if (len == 0u) {
        return 0;
    }
    if (src == NULL || perm == NULL || dst == NULL || (mode != 0u && signs == NULL)) {
        return -1;
    }
    for (size_t i = 0u; i < len; ++i) {
        const uint32_t idx = perm[i];
        if ((size_t)idx >= len) {
            return -1;
        }
        const float v = src[idx];
        if (mode == 0u) {
            dst[i] = v;
        } else if (mode == 1u) {
            dst[i] = v * signs[i];
        } else {
            dst[i] = (v * inv_scale) * signs[i];
        }
    }
    return 0;
}

int aemi_permute_scale_f32(
    const float *src, const uint32_t *perm, const float *signs, float inv_scale,
    float *dst, size_t len, uint32_t mode
) {
    return aemi_permute_scale_f32_scalar(src, perm, signs, inv_scale, dst, len, mode);
}

// MARK: - Layout transforms: sequential blocked <-> vm8 (256-byte units)

void aemi_tq_seq_to_vm8(uint8_t *blocked, size_t n_blocks, size_t n_groups) {
    if (blocked == NULL || n_blocks == 0u || n_groups == 0u || (n_groups % 8u) != 0u) {
        return;
    }
    const size_t total_units = n_blocks * (n_groups / 8u);
    uint8_t tmp[AEMI_TQ_VM8_UNIT];
    for (size_t u = 0u; u < total_units; ++u) {
        uint8_t *unit = blocked + u * AEMI_TQ_VM8_UNIT;
        __builtin_memcpy(tmp, unit, AEMI_TQ_VM8_UNIT);
        for (size_t g = 0u; g < 8u; ++g) {
            for (size_t v = 0u; v < AEMI_TQ_BLOCK; ++v) {
                unit[(v >> 1) * 16u + (v & 1u) * 8u + g] = tmp[g * AEMI_TQ_BLOCK + v];
            }
        }
    }
}

void aemi_tq_vm8_to_seq(uint8_t *blocked, size_t n_blocks, size_t n_groups) {
    if (blocked == NULL || n_blocks == 0u || n_groups == 0u || (n_groups % 8u) != 0u) {
        return;
    }
    const size_t total_units = n_blocks * (n_groups / 8u);
    uint8_t tmp[AEMI_TQ_VM8_UNIT];
    for (size_t u = 0u; u < total_units; ++u) {
        uint8_t *unit = blocked + u * AEMI_TQ_VM8_UNIT;
        __builtin_memcpy(tmp, unit, AEMI_TQ_VM8_UNIT);
        for (size_t g = 0u; g < 8u; ++g) {
            for (size_t v = 0u; v < AEMI_TQ_BLOCK; ++v) {
                unit[g * AEMI_TQ_BLOCK + v] = tmp[(v >> 1) * 16u + (v & 1u) * 8u + g];
            }
        }
    }
}

// MARK: - Nibble-LUT blocked scorer (shared by 4-bit and 2-bit: 2 nibbles/byte, 16-entry LUTs)

static void aemi_tq_score_nibble_lut_scalar_impl(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    if (blocked_codes == NULL || luts == NULL || vec_scales == NULL || out == NULL || n_vectors == 0u) {
        return;
    }
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out[v] = -INFINITY;
            }
            continue;
        }
        float fa[AEMI_TQ_BLOCK];
        for (size_t lane = 0u; lane < AEMI_TQ_BLOCK; ++lane) {
            fa[lane] = bias;
        }
        const uint8_t *blk = blocked_codes + b * n_groups * AEMI_TQ_BLOCK;
        for (size_t g0 = 0u; g0 < n_groups; g0 += AEMI_TQ_FLUSH_EVERY) {
            const size_t g1 = (g0 + AEMI_TQ_FLUSH_EVERY < n_groups) ? (g0 + AEMI_TQ_FLUSH_EVERY) : n_groups;
            uint16_t acc[AEMI_TQ_BLOCK];
            for (size_t lane = 0u; lane < AEMI_TQ_BLOCK; ++lane) {
                acc[lane] = 0u;
            }
            for (size_t g = g0; g < g1; ++g) {
                const uint8_t *lut_lo = luts + g * 32u;
                const uint8_t *lut_hi = lut_lo + 16u;
                const uint8_t *cp = blk + g * AEMI_TQ_BLOCK;
                for (size_t lane = 0u; lane < AEMI_TQ_BLOCK; ++lane) {
                    const uint8_t code = cp[lane];
                    acc[lane] = (uint16_t)(acc[lane] + (uint16_t)lut_lo[code & 0x0Fu] + (uint16_t)lut_hi[code >> 4]);
                }
            }
            for (size_t lane = 0u; lane < AEMI_TQ_BLOCK; ++lane) {
                fa[lane] += scale * (float)acc[lane];
            }
        }
        for (size_t v = base; v < end; ++v) {
            out[v] = aemi_tq_mask_allows(mask, v) ? (fa[v - base] * vec_scales[v]) : -INFINITY;
        }
    }
}

#if defined(__aarch64__)
static void aemi_tq_score_nibble_lut_neon_impl(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    const uint8x16_t nib_mask = vdupq_n_u8(0x0Fu);
    const float32x4_t v_scale = vdupq_n_f32(scale);
    const float32x4_t v_bias = vdupq_n_f32(bias);

    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out[v] = -INFINITY;
            }
            continue;
        }
        float32x4_t fa0 = v_bias, fa1 = v_bias, fa2 = v_bias, fa3 = v_bias;
        float32x4_t fa4 = v_bias, fa5 = v_bias, fa6 = v_bias, fa7 = v_bias;
        const uint8_t *blk = blocked_codes + b * n_groups * AEMI_TQ_BLOCK;

        for (size_t g0 = 0u; g0 < n_groups; g0 += AEMI_TQ_FLUSH_EVERY) {
            const size_t g1 = (g0 + AEMI_TQ_FLUSH_EVERY < n_groups) ? (g0 + AEMI_TQ_FLUSH_EVERY) : n_groups;
            uint16x8_t a0 = vdupq_n_u16(0u), a1 = vdupq_n_u16(0u);
            uint16x8_t a2 = vdupq_n_u16(0u), a3 = vdupq_n_u16(0u);
            for (size_t g = g0; g < g1; ++g) {
                const uint8_t *lp = luts + g * 32u;
                const uint8x16_t lut_lo = vld1q_u8(lp);
                const uint8x16_t lut_hi = vld1q_u8(lp + 16u);
                const uint8_t *cp = blk + g * AEMI_TQ_BLOCK;
                const uint8x16_t c0 = vld1q_u8(cp);
                const uint8x16_t c1 = vld1q_u8(cp + 16u);
                const uint8x16_t s0 = vaddq_u8(
                    vqtbl1q_u8(lut_lo, vandq_u8(c0, nib_mask)),
                    vqtbl1q_u8(lut_hi, vshrq_n_u8(c0, 4)));
                const uint8x16_t s1 = vaddq_u8(
                    vqtbl1q_u8(lut_lo, vandq_u8(c1, nib_mask)),
                    vqtbl1q_u8(lut_hi, vshrq_n_u8(c1, 4)));
                a0 = vaddw_u8(a0, vget_low_u8(s0));
                a1 = vaddw_u8(a1, vget_high_u8(s0));
                a2 = vaddw_u8(a2, vget_low_u8(s1));
                a3 = vaddw_u8(a3, vget_high_u8(s1));
            }
            fa0 = vfmaq_f32(fa0, v_scale, vcvtq_f32_u32(vmovl_u16(vget_low_u16(a0))));
            fa1 = vfmaq_f32(fa1, v_scale, vcvtq_f32_u32(vmovl_u16(vget_high_u16(a0))));
            fa2 = vfmaq_f32(fa2, v_scale, vcvtq_f32_u32(vmovl_u16(vget_low_u16(a1))));
            fa3 = vfmaq_f32(fa3, v_scale, vcvtq_f32_u32(vmovl_u16(vget_high_u16(a1))));
            fa4 = vfmaq_f32(fa4, v_scale, vcvtq_f32_u32(vmovl_u16(vget_low_u16(a2))));
            fa5 = vfmaq_f32(fa5, v_scale, vcvtq_f32_u32(vmovl_u16(vget_high_u16(a2))));
            fa6 = vfmaq_f32(fa6, v_scale, vcvtq_f32_u32(vmovl_u16(vget_low_u16(a3))));
            fa7 = vfmaq_f32(fa7, v_scale, vcvtq_f32_u32(vmovl_u16(vget_high_u16(a3))));
        }

        if (end - base == AEMI_TQ_BLOCK && mask == NULL) {
            const float *vs = vec_scales + base;
            float *dst = out + base;
            vst1q_f32(dst + 0u, vmulq_f32(fa0, vld1q_f32(vs + 0u)));
            vst1q_f32(dst + 4u, vmulq_f32(fa1, vld1q_f32(vs + 4u)));
            vst1q_f32(dst + 8u, vmulq_f32(fa2, vld1q_f32(vs + 8u)));
            vst1q_f32(dst + 12u, vmulq_f32(fa3, vld1q_f32(vs + 12u)));
            vst1q_f32(dst + 16u, vmulq_f32(fa4, vld1q_f32(vs + 16u)));
            vst1q_f32(dst + 20u, vmulq_f32(fa5, vld1q_f32(vs + 20u)));
            vst1q_f32(dst + 24u, vmulq_f32(fa6, vld1q_f32(vs + 24u)));
            vst1q_f32(dst + 28u, vmulq_f32(fa7, vld1q_f32(vs + 28u)));
        } else {
            float tmp[AEMI_TQ_BLOCK];
            vst1q_f32(tmp + 0u, fa0);
            vst1q_f32(tmp + 4u, fa1);
            vst1q_f32(tmp + 8u, fa2);
            vst1q_f32(tmp + 12u, fa3);
            vst1q_f32(tmp + 16u, fa4);
            vst1q_f32(tmp + 20u, fa5);
            vst1q_f32(tmp + 24u, fa6);
            vst1q_f32(tmp + 28u, fa7);
            for (size_t v = base; v < end; ++v) {
                out[v] = aemi_tq_mask_allows(mask, v) ? (tmp[v - base] * vec_scales[v]) : -INFINITY;
            }
        }
    }
}
#endif

#if defined(__x86_64__)
__attribute__((target("avx2,fma")))
static void aemi_tq_score_nibble_lut_avx2_impl(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    const __m256i nib_mask = _mm256_set1_epi8(0x0F);
    const __m256i zero = _mm256_setzero_si256();
    const __m256 v_scale = _mm256_set1_ps(scale);
    const __m256 v_bias = _mm256_set1_ps(bias);

    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out[v] = -INFINITY;
            }
            continue;
        }
        __m256 fa0 = v_bias, fa1 = v_bias, fa2 = v_bias, fa3 = v_bias;
        const uint8_t *blk = blocked_codes + b * n_groups * AEMI_TQ_BLOCK;

        for (size_t g0 = 0u; g0 < n_groups; g0 += AEMI_TQ_FLUSH_EVERY) {
            const size_t g1 = (g0 + AEMI_TQ_FLUSH_EVERY < n_groups) ? (g0 + AEMI_TQ_FLUSH_EVERY) : n_groups;
            __m256i a_lo = zero, a_hi = zero;
            for (size_t g = g0; g < g1; ++g) {
                const uint8_t *lp = luts + g * 32u;
                __m128i t_lo128 = _mm_loadu_si128((const __m128i *)(const void *)lp);
                __m128i t_hi128 = _mm_loadu_si128((const __m128i *)(const void *)(lp + 16u));
                __m256i lut_lo = _mm256_broadcastsi128_si256(t_lo128);
                __m256i lut_hi = _mm256_broadcastsi128_si256(t_hi128);
                __m256i c = _mm256_loadu_si256((const __m256i *)(const void *)(blk + g * AEMI_TQ_BLOCK));
                __m256i clo = _mm256_and_si256(c, nib_mask);
                __m256i chi = _mm256_and_si256(_mm256_srli_epi16(c, 4), nib_mask);
                __m256i sum8 = _mm256_add_epi8(
                    _mm256_shuffle_epi8(lut_lo, clo), _mm256_shuffle_epi8(lut_hi, chi));
                a_lo = _mm256_add_epi16(a_lo, _mm256_unpacklo_epi8(sum8, zero));
                a_hi = _mm256_add_epi16(a_hi, _mm256_unpackhi_epi8(sum8, zero));
            }
            // Lanes in a_lo: [0..7 | 16..23], a_hi: [8..15 | 24..31]
            __m128i v0_7 = _mm256_castsi256_si128(a_lo);
            __m128i v8_15 = _mm256_castsi256_si128(a_hi);
            __m128i v16_23 = _mm256_extracti128_si256(a_lo, 1);
            __m128i v24_31 = _mm256_extracti128_si256(a_hi, 1);
            fa0 = _mm256_fmadd_ps(v_scale, _mm256_cvtepi32_ps(_mm256_cvtepu16_epi32(v0_7)), fa0);
            fa1 = _mm256_fmadd_ps(v_scale, _mm256_cvtepi32_ps(_mm256_cvtepu16_epi32(v8_15)), fa1);
            fa2 = _mm256_fmadd_ps(v_scale, _mm256_cvtepi32_ps(_mm256_cvtepu16_epi32(v16_23)), fa2);
            fa3 = _mm256_fmadd_ps(v_scale, _mm256_cvtepi32_ps(_mm256_cvtepu16_epi32(v24_31)), fa3);
        }

        float tmp[AEMI_TQ_BLOCK];
        _mm256_storeu_ps(tmp + 0u, fa0);
        _mm256_storeu_ps(tmp + 8u, fa1);
        _mm256_storeu_ps(tmp + 16u, fa2);
        _mm256_storeu_ps(tmp + 24u, fa3);
        for (size_t v = base; v < end; ++v) {
            out[v] = aemi_tq_mask_allows(mask, v) ? (tmp[v - base] * vec_scales[v]) : -INFINITY;
        }
    }
}
#endif

void aemi_tq_score_u4_lut_scalar(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    aemi_tq_score_nibble_lut_scalar_impl(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
}

void aemi_tq_score_u4_lut(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    if (blocked_codes == NULL || luts == NULL || vec_scales == NULL || out == NULL || n_vectors == 0u) {
        return;
    }
#if defined(__aarch64__)
    aemi_tq_score_nibble_lut_neon_impl(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
#elif defined(__x86_64__)
    if (aemi_cpu_has(AEMI_CPU_AVX2) && aemi_cpu_has(AEMI_CPU_FMA)) {
        aemi_tq_score_nibble_lut_avx2_impl(
            blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
        return;
    }
    aemi_tq_score_nibble_lut_scalar_impl(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
#else
    aemi_tq_score_nibble_lut_scalar_impl(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
#endif
}

void aemi_tq_score_u2_lut_scalar(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    aemi_tq_score_nibble_lut_scalar_impl(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
}

void aemi_tq_score_u2_lut(
    const uint8_t *blocked_codes, const uint8_t *luts, size_t n_groups,
    float scale, float bias, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    aemi_tq_score_u4_lut(blocked_codes, luts, n_groups, scale, bias, vec_scales, n_vectors, mask, out);
}

// MARK: - 4-bit ARMv8.6 i8mm SMMLA scorer over vm8 layout (zero ZIP/transpose, int32 accum)

void aemi_tq_score_u4_smmla_scalar(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q_even_i8, const int8_t *q_odd_i8, size_t n_groups,
    float q_scale, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    if (vm8_codes == NULL || cent_i8 == NULL || q_even_i8 == NULL || q_odd_i8 == NULL ||
        vec_scales == NULL || out == NULL || n_vectors == 0u || (n_groups % 8u) != 0u) {
        return;
    }
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    const size_t n_octs = n_groups / 8u;
    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out[v] = -INFINITY;
            }
            continue;
        }
        int32_t acc[AEMI_TQ_BLOCK];
        for (size_t lane = 0u; lane < AEMI_TQ_BLOCK; ++lane) {
            acc[lane] = 0;
        }
        const uint8_t *blk = vm8_codes + b * n_octs * AEMI_TQ_VM8_UNIT;
        for (size_t o = 0u; o < n_octs; ++o) {
            const uint8_t *unit = blk + o * AEMI_TQ_VM8_UNIT;
            const int8_t *qe = q_even_i8 + o * 8u;
            const int8_t *qo = q_odd_i8 + o * 8u;
            for (size_t v = 0u; v < AEMI_TQ_BLOCK; ++v) {
                const uint8_t *vp = unit + (v >> 1) * 16u + (v & 1u) * 8u;
                int32_t s = 0;
                for (size_t j = 0u; j < 8u; ++j) {
                    const uint8_t code = vp[j];
                    s += (int32_t)qe[j] * (int32_t)cent_i8[code & 0x0Fu];
                    s += (int32_t)qo[j] * (int32_t)cent_i8[code >> 4];
                }
                acc[v] += s;
            }
        }
        for (size_t v = base; v < end; ++v) {
            out[v] = aemi_tq_mask_allows(mask, v) ? ((q_scale * (float)acc[v - base]) * vec_scales[v]) : -INFINITY;
        }
    }
}

#if defined(__aarch64__)
__attribute__((target("+i8mm")))
static void aemi_tq_score_u4_smmla_impl(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q_even_i8, const int8_t *q_odd_i8, size_t n_groups,
    float q_scale, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    const size_t n_octs = n_groups / 8u;
    const int8x16_t tbl = vld1q_s8(cent_i8);
    const uint8x16_t nib_mask = vdupq_n_u8(0x0Fu);
    const float32x4_t v_qscale = vdupq_n_f32(q_scale);

    // Process 8 vectors (4 vector-pairs) per unrolled pass using 4 int32x4 accumulators,
    // repeated 4 times across the 32-vector block (keeps live registers comfortably inside V0..V31).
    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out[v] = -INFINITY;
            }
            continue;
        }
        // 16 vector pairs (32 vectors total). Each SMMLA computes 2x2: row 0 = query, row 1 = query (duplicate),
        // cols 0,1 = vectors (2p, 2p+1) -> lanes [0, 1] of int32x4 hold dots for vectors (2p, 2p+1).
        int32x4_t acc[16];
        for (size_t p = 0u; p < 16u; ++p) {
            acc[p] = vdupq_n_s32(0);
        }
        const uint8_t *blk = vm8_codes + b * n_octs * AEMI_TQ_VM8_UNIT;
        for (size_t o = 0u; o < n_octs; ++o) {
            const uint8_t *unit = blk + o * AEMI_TQ_VM8_UNIT;
            const int8x8_t qe8 = vld1_s8(q_even_i8 + o * 8u);
            const int8x8_t qo8 = vld1_s8(q_odd_i8 + o * 8u);
            // Row 0 of A = query[0..7], Row 1 of A = 0 (unused; or query[0..7] for single-query).
            const int8x16_t a_even = vcombine_s8(qe8, qe8);
            const int8x16_t a_odd = vcombine_s8(qo8, qo8);
            for (size_t p = 0u; p < 16u; ++p) {
                const uint8x16_t raw = vld1q_u8(unit + p * 16u);
                const int8x16_t b_even = vqtbl1q_s8(tbl, vandq_u8(raw, nib_mask));
                const int8x16_t b_odd = vqtbl1q_s8(tbl, vshrq_n_u8(raw, 4));
                acc[p] = vmmlaq_s32(acc[p], a_even, b_even);
                acc[p] = vmmlaq_s32(acc[p], a_odd, b_odd);
            }
        }
        // Extract lanes [0, 1] from each pair (p = 0..15) into 8 float32x4 vectors.
        if (end - base == AEMI_TQ_BLOCK && mask == NULL) {
            for (size_t q = 0u; q < 8u; ++q) {
                const int32x4_t p0 = acc[q * 2u];
                const int32x4_t p1 = acc[q * 2u + 1u];
                const int32x4_t four = vcombine_s32(vget_low_s32(p0), vget_low_s32(p1));
                const float32x4_t f = vmulq_f32(vcvtq_f32_s32(four), v_qscale);
                vst1q_f32(out + base + q * 4u, vmulq_f32(f, vld1q_f32(vec_scales + base + q * 4u)));
            }
        } else {
            for (size_t p = 0u; p < 16u; ++p) {
                const size_t v0 = base + p * 2u;
                const size_t v1 = v0 + 1u;
                if (v0 < end) {
                    const int32_t d0 = vgetq_lane_s32(acc[p], 0);
                    out[v0] = aemi_tq_mask_allows(mask, v0) ? ((q_scale * (float)d0) * vec_scales[v0]) : -INFINITY;
                }
                if (v1 < end) {
                    const int32_t d1 = vgetq_lane_s32(acc[p], 1);
                    out[v1] = aemi_tq_mask_allows(mask, v1) ? ((q_scale * (float)d1) * vec_scales[v1]) : -INFINITY;
                }
            }
        }
    }
}
#endif

void aemi_tq_score_u4_smmla(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q_even_i8, const int8_t *q_odd_i8, size_t n_groups,
    float q_scale, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out
) {
    if (vm8_codes == NULL || cent_i8 == NULL || q_even_i8 == NULL || q_odd_i8 == NULL ||
        vec_scales == NULL || out == NULL || n_vectors == 0u || (n_groups % 8u) != 0u) {
        return;
    }
#if defined(__aarch64__)
    if (aemi_cpu_has(AEMI_CPU_I8MM)) {
        aemi_tq_score_u4_smmla_impl(
            vm8_codes, cent_i8, q_even_i8, q_odd_i8, n_groups, q_scale, vec_scales, n_vectors, mask, out);
        return;
    }
#endif
    aemi_tq_score_u4_smmla_scalar(
        vm8_codes, cent_i8, q_even_i8, q_odd_i8, n_groups, q_scale, vec_scales, n_vectors, mask, out);
}

void aemi_tq_score_u4_smmla_batch2_scalar(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q0_even_i8, const int8_t *q0_odd_i8, float q0_scale,
    const int8_t *q1_even_i8, const int8_t *q1_odd_i8, float q1_scale,
    size_t n_groups, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out0, float *out1
) {
    aemi_tq_score_u4_smmla_scalar(
        vm8_codes, cent_i8, q0_even_i8, q0_odd_i8, n_groups, q0_scale, vec_scales, n_vectors, mask, out0);
    aemi_tq_score_u4_smmla_scalar(
        vm8_codes, cent_i8, q1_even_i8, q1_odd_i8, n_groups, q1_scale, vec_scales, n_vectors, mask, out1);
}

#if defined(__aarch64__)
__attribute__((target("+i8mm")))
static void aemi_tq_score_u4_smmla_batch2_impl(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q0_even_i8, const int8_t *q0_odd_i8, float q0_scale,
    const int8_t *q1_even_i8, const int8_t *q1_odd_i8, float q1_scale,
    size_t n_groups, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out0, float *out1
) {
    const size_t n_blocks = (n_vectors + AEMI_TQ_BLOCK - 1u) / AEMI_TQ_BLOCK;
    const size_t n_octs = n_groups / 8u;
    const int8x16_t tbl = vld1q_s8(cent_i8);
    const uint8x16_t nib_mask = vdupq_n_u8(0x0Fu);
    const float32x4_t v_q0s = vdupq_n_f32(q0_scale);
    const float32x4_t v_q1s = vdupq_n_f32(q1_scale);

    for (size_t b = 0u; b < n_blocks; ++b) {
        const size_t base = b * AEMI_TQ_BLOCK;
        const size_t end = (base + AEMI_TQ_BLOCK < n_vectors) ? (base + AEMI_TQ_BLOCK) : n_vectors;
        if (!aemi_tq_mask_block32_any(mask, b)) {
            for (size_t v = base; v < end; ++v) {
                out0[v] = -INFINITY;
                out1[v] = -INFINITY;
            }
            continue;
        }
        int32x4_t acc[16];
        for (size_t p = 0u; p < 16u; ++p) {
            acc[p] = vdupq_n_s32(0);
        }
        const uint8_t *blk = vm8_codes + b * n_octs * AEMI_TQ_VM8_UNIT;
        for (size_t o = 0u; o < n_octs; ++o) {
            const uint8_t *unit = blk + o * AEMI_TQ_VM8_UNIT;
            const int8x16_t a_even = vcombine_s8(vld1_s8(q0_even_i8 + o * 8u), vld1_s8(q1_even_i8 + o * 8u));
            const int8x16_t a_odd = vcombine_s8(vld1_s8(q0_odd_i8 + o * 8u), vld1_s8(q1_odd_i8 + o * 8u));
            for (size_t p = 0u; p < 16u; ++p) {
                const uint8x16_t raw = vld1q_u8(unit + p * 16u);
                const int8x16_t b_even = vqtbl1q_s8(tbl, vandq_u8(raw, nib_mask));
                const int8x16_t b_odd = vqtbl1q_s8(tbl, vshrq_n_u8(raw, 4));
                acc[p] = vmmlaq_s32(acc[p], a_even, b_even);
                acc[p] = vmmlaq_s32(acc[p], a_odd, b_odd);
            }
        }
        if (end - base == AEMI_TQ_BLOCK && mask == NULL) {
            for (size_t q = 0u; q < 8u; ++q) {
                const int32x4_t p0 = acc[q * 2u];
                const int32x4_t p1 = acc[q * 2u + 1u];
                const float32x4_t vs = vld1q_f32(vec_scales + base + q * 4u);
                const int32x4_t row0 = vcombine_s32(vget_low_s32(p0), vget_low_s32(p1));
                const int32x4_t row1 = vcombine_s32(vget_high_s32(p0), vget_high_s32(p1));
                vst1q_f32(out0 + base + q * 4u, vmulq_f32(vmulq_f32(vcvtq_f32_s32(row0), v_q0s), vs));
                vst1q_f32(out1 + base + q * 4u, vmulq_f32(vmulq_f32(vcvtq_f32_s32(row1), v_q1s), vs));
            }
        } else {
            for (size_t p = 0u; p < 16u; ++p) {
                const size_t v0 = base + p * 2u;
                const size_t v1 = v0 + 1u;
                if (v0 < end) {
                    const int allow = aemi_tq_mask_allows(mask, v0);
                    out0[v0] = allow ? ((q0_scale * (float)vgetq_lane_s32(acc[p], 0)) * vec_scales[v0]) : -INFINITY;
                    out1[v0] = allow ? ((q1_scale * (float)vgetq_lane_s32(acc[p], 2)) * vec_scales[v0]) : -INFINITY;
                }
                if (v1 < end) {
                    const int allow = aemi_tq_mask_allows(mask, v1);
                    out0[v1] = allow ? ((q0_scale * (float)vgetq_lane_s32(acc[p], 1)) * vec_scales[v1]) : -INFINITY;
                    out1[v1] = allow ? ((q1_scale * (float)vgetq_lane_s32(acc[p], 3)) * vec_scales[v1]) : -INFINITY;
                }
            }
        }
    }
}
#endif

void aemi_tq_score_u4_smmla_batch2(
    const uint8_t *vm8_codes, const int8_t cent_i8[16],
    const int8_t *q0_even_i8, const int8_t *q0_odd_i8, float q0_scale,
    const int8_t *q1_even_i8, const int8_t *q1_odd_i8, float q1_scale,
    size_t n_groups, const float *vec_scales, size_t n_vectors,
    const uint64_t *mask, float *out0, float *out1
) {
    if (vm8_codes == NULL || cent_i8 == NULL || q0_even_i8 == NULL || q0_odd_i8 == NULL ||
        q1_even_i8 == NULL || q1_odd_i8 == NULL || vec_scales == NULL || out0 == NULL ||
        out1 == NULL || n_vectors == 0u || (n_groups % 8u) != 0u) {
        return;
    }
#if defined(__aarch64__)
    if (aemi_cpu_has(AEMI_CPU_I8MM)) {
        aemi_tq_score_u4_smmla_batch2_impl(
            vm8_codes, cent_i8, q0_even_i8, q0_odd_i8, q0_scale,
            q1_even_i8, q1_odd_i8, q1_scale, n_groups, vec_scales, n_vectors, mask, out0, out1);
        return;
    }
#endif
    aemi_tq_score_u4_smmla_batch2_scalar(
        vm8_codes, cent_i8, q0_even_i8, q0_odd_i8, q0_scale,
        q1_even_i8, q1_odd_i8, q1_scale, n_groups, vec_scales, n_vectors, mask, out0, out1);
}

// MARK: - 1-bit MSB sign-plane fast scanner with u64 mask block skip

void aemi_tq_scan_sign1_scalar(
    const uint8_t *q_planes, const uint8_t *sign_corpus, size_t width,
    size_t n_vectors, const uint64_t *mask, uint32_t *out
) {
    if (q_planes == NULL || sign_corpus == NULL || out == NULL || n_vectors == 0u || width == 0u) {
        return;
    }
    const uint8_t *p0 = q_planes;
    const uint8_t *p1 = q_planes + width;
    const uint8_t *p2 = q_planes + width * 2u;
    const uint8_t *p3 = q_planes + width * 3u;
    for (size_t v = 0u; v < n_vectors; ++v) {
        if (!aemi_tq_mask_allows(mask, v)) {
            out[v] = 0u;
            continue;
        }
        const uint8_t *c = sign_corpus + v * width;
        uint32_t c0 = 0u, c1 = 0u, c2 = 0u, c3 = 0u;
        size_t i = 0u;
        for (; i + 8u <= width; i += 8u) {
            uint64_t cv, q0, q1, q2, q3;
            __builtin_memcpy(&cv, c + i, 8u);
            __builtin_memcpy(&q0, p0 + i, 8u);
            __builtin_memcpy(&q1, p1 + i, 8u);
            __builtin_memcpy(&q2, p2 + i, 8u);
            __builtin_memcpy(&q3, p3 + i, 8u);
            c0 += (uint32_t)__builtin_popcountll(q0 & cv);
            c1 += (uint32_t)__builtin_popcountll(q1 & cv);
            c2 += (uint32_t)__builtin_popcountll(q2 & cv);
            c3 += (uint32_t)__builtin_popcountll(q3 & cv);
        }
        for (; i < width; ++i) {
            const uint8_t cv = c[i];
            c0 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p0[i] & cv));
            c1 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p1[i] & cv));
            c2 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p2[i] & cv));
            c3 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p3[i] & cv));
        }
        out[v] = c0 + (c1 << 1u) + (c2 << 2u) + (c3 << 3u);
    }
}

void aemi_tq_scan_sign1(
    const uint8_t *q_planes, const uint8_t *sign_corpus, size_t width,
    size_t n_vectors, const uint64_t *mask, uint32_t *out
) {
    if (q_planes == NULL || sign_corpus == NULL || out == NULL || n_vectors == 0u || width == 0u) {
        return;
    }
    if (mask == NULL) {
        aemi_rabitq_scan4(q_planes, sign_corpus, width, n_vectors, out);
        return;
    }
    // Chunk by 64-vector mask words: skip zero words completely, dispatch full-1 words to SIMD `aemi_rabitq_scan4`.
    const size_t n_words = (n_vectors + 63u) >> 6u;
    for (size_t w = 0u; w < n_words; ++w) {
        const size_t base = w << 6u;
        const size_t chunk = (base + 64u <= n_vectors) ? 64u : (n_vectors - base);
        const uint64_t mw = mask[w];
        if (mw == 0ULL) {
            for (size_t i = 0u; i < chunk; ++i) {
                out[base + i] = 0u;
            }
            continue;
        }
        aemi_rabitq_scan4(q_planes, sign_corpus + base * width, width, chunk, out + base);
        if (mw != ~0ULL) {
            for (size_t i = 0u; i < chunk; ++i) {
                if (((mw >> i) & 1ULL) == 0ULL) {
                    out[base + i] = 0u;
                }
            }
        }
    }
}

// MARK: - Exact float32 shortlist rescorer (4-bit seq/vm8 & 2-bit seq)

void aemi_tq_rescore_f32(
    const uint8_t *blocked_codes, size_t n_groups, uint32_t bits, uint32_t is_vm8,
    const float *q_rot, const float *centroids, const float *vec_scales,
    size_t n_vectors, const uint32_t *candidates, size_t n_cand, float *out
) {
    if (blocked_codes == NULL || q_rot == NULL || centroids == NULL || vec_scales == NULL ||
        candidates == NULL || out == NULL || n_cand == 0u) {
        return;
    }
    for (size_t ci = 0u; ci < n_cand; ++ci) {
        const size_t v = (size_t)candidates[ci];
        if (v >= n_vectors) {
            out[ci] = -INFINITY;
            continue;
        }
        const size_t b = v / AEMI_TQ_BLOCK;
        const size_t lane = v % AEMI_TQ_BLOCK;
        const size_t blk_base = b * n_groups * AEMI_TQ_BLOCK;
        float dot = 0.0f;
        if (bits == 4u) {
            if (is_vm8 != 0u && (n_groups % 8u) == 0u) {
                const size_t n_octs = n_groups / 8u;
                const uint8_t *blk = blocked_codes + blk_base;
                for (size_t o = 0u; o < n_octs; ++o) {
                    const uint8_t *vp = blk + o * AEMI_TQ_VM8_UNIT + (lane >> 1) * 16u + (lane & 1u) * 8u;
                    const float *qp = q_rot + o * 16u;
                    for (size_t j = 0u; j < 8u; ++j) {
                        const uint8_t code = vp[j];
                        dot += qp[j * 2u] * centroids[code & 0x0Fu];
                        dot += qp[j * 2u + 1u] * centroids[code >> 4];
                    }
                }
            } else {
                const uint8_t *blk = blocked_codes + blk_base;
                for (size_t g = 0u; g < n_groups; ++g) {
                    const uint8_t code = blk[g * AEMI_TQ_BLOCK + lane];
                    dot += q_rot[g * 2u] * centroids[code & 0x0Fu];
                    dot += q_rot[g * 2u + 1u] * centroids[code >> 4];
                }
            }
        } else if (bits == 2u) {
            const uint8_t *blk = blocked_codes + blk_base;
            for (size_t g = 0u; g < n_groups; ++g) {
                const uint8_t code = blk[g * AEMI_TQ_BLOCK + lane];
                dot += q_rot[g * 4u + 0u] * centroids[code & 0x03u];
                dot += q_rot[g * 4u + 1u] * centroids[(code >> 2) & 0x03u];
                dot += q_rot[g * 4u + 2u] * centroids[(code >> 4) & 0x03u];
                dot += q_rot[g * 4u + 3u] * centroids[(code >> 6) & 0x03u];
            }
        } else {
            out[ci] = -INFINITY;
            continue;
        }
        out[ci] = dot * vec_scales[v];
    }
}
