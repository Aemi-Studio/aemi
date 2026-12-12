//
//  aemi_vector.c
//  CAemiKernels
//
//  Portable, libc-free SIMD kernels for dense embedding vector math (single-precision dot product,
//  squared L2 norm, scalar scaling, mixed int8*f32 dot product, and symmetric Gram matrix A * A^T).
//  Runtime-dispatched via CAemiCPU across arm64 NEON, x86-64 AVX2+FMA / SSE2, and exact scalar
//  reference fallbacks. No Foundation, no libm, no Accelerate/OpenBLAS dependency: builds identically
//  on macOS, Linux (arm64 & x86-64), and Embedded Swift.
//

#include "CAemiKernels.h"

#include <CAemiCPU.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

// MARK: - Scalar references (differential-test oracles)

float aemi_dot_f32_scalar(const float *a, const float *b, size_t len) {
    float acc = 0.0f;
    for (size_t i = 0; i < len; ++i) {
        acc += a[i] * b[i];
    }
    return acc;
}

float aemi_l2_norm_sq_f32_scalar(const float *a, size_t len) {
    float acc = 0.0f;
    for (size_t i = 0; i < len; ++i) {
        acc += a[i] * a[i];
    }
    return acc;
}

void aemi_scale_f32_scalar(float *dst, const float *src, size_t len, float scale) {
    for (size_t i = 0; i < len; ++i) {
        dst[i] = src[i] * scale;
    }
}

float aemi_dot_i8_f32_scalar(const float *query, const int8_t *quantized, size_t len) {
    float acc = 0.0f;
    for (size_t i = 0; i < len; ++i) {
        acc += query[i] * (float)quantized[i];
    }
    return acc;
}

void aemi_gram_f32_scalar(const float *a, size_t count, size_t dims, float *out) {
    for (size_t i = 0; i < count; ++i) {
        const float *row_i = a + i * dims;
        for (size_t j = i; j < count; ++j) {
            const float value = aemi_dot_f32_scalar(row_i, a + j * dims, dims);
            out[i * count + j] = value;
            out[j * count + i] = value;
        }
    }
}

// MARK: - arm64 NEON

#if defined(__aarch64__)

static float aemi_dot_f32_neon(const float *a, const float *b, size_t len) {
    float32x4_t s0 = vdupq_n_f32(0.0f);
    float32x4_t s1 = vdupq_n_f32(0.0f);
    float32x4_t s2 = vdupq_n_f32(0.0f);
    float32x4_t s3 = vdupq_n_f32(0.0f);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        s0 = vfmaq_f32(s0, vld1q_f32(a + i), vld1q_f32(b + i));
        s1 = vfmaq_f32(s1, vld1q_f32(a + i + 4), vld1q_f32(b + i + 4));
        s2 = vfmaq_f32(s2, vld1q_f32(a + i + 8), vld1q_f32(b + i + 8));
        s3 = vfmaq_f32(s3, vld1q_f32(a + i + 12), vld1q_f32(b + i + 12));
    }
    for (; i + 4 <= len; i += 4) {
        s0 = vfmaq_f32(s0, vld1q_f32(a + i), vld1q_f32(b + i));
    }
    float acc = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
    for (; i < len; ++i) {
        acc += a[i] * b[i];
    }
    return acc;
}

static float aemi_l2_norm_sq_f32_neon(const float *a, size_t len) {
    float32x4_t s0 = vdupq_n_f32(0.0f);
    float32x4_t s1 = vdupq_n_f32(0.0f);
    float32x4_t s2 = vdupq_n_f32(0.0f);
    float32x4_t s3 = vdupq_n_f32(0.0f);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        float32x4_t v0 = vld1q_f32(a + i);
        float32x4_t v1 = vld1q_f32(a + i + 4);
        float32x4_t v2 = vld1q_f32(a + i + 8);
        float32x4_t v3 = vld1q_f32(a + i + 12);
        s0 = vfmaq_f32(s0, v0, v0);
        s1 = vfmaq_f32(s1, v1, v1);
        s2 = vfmaq_f32(s2, v2, v2);
        s3 = vfmaq_f32(s3, v3, v3);
    }
    for (; i + 4 <= len; i += 4) {
        float32x4_t v0 = vld1q_f32(a + i);
        s0 = vfmaq_f32(s0, v0, v0);
    }
    float acc = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
    for (; i < len; ++i) {
        acc += a[i] * a[i];
    }
    return acc;
}

static void aemi_scale_f32_neon(float *dst, const float *src, size_t len, float scale) {
    float32x4_t vs = vdupq_n_f32(scale);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        float32x4_t v0 = vld1q_f32(src + i);
        float32x4_t v1 = vld1q_f32(src + i + 4);
        float32x4_t v2 = vld1q_f32(src + i + 8);
        float32x4_t v3 = vld1q_f32(src + i + 12);
        vst1q_f32(dst + i, vmulq_f32(v0, vs));
        vst1q_f32(dst + i + 4, vmulq_f32(v1, vs));
        vst1q_f32(dst + i + 8, vmulq_f32(v2, vs));
        vst1q_f32(dst + i + 12, vmulq_f32(v3, vs));
    }
    for (; i + 4 <= len; i += 4) {
        vst1q_f32(dst + i, vmulq_f32(vld1q_f32(src + i), vs));
    }
    for (; i < len; ++i) {
        dst[i] = src[i] * scale;
    }
}

static float aemi_dot_i8_f32_neon(const float *query, const int8_t *quantized, size_t len) {
    float32x4_t s0 = vdupq_n_f32(0.0f);
    float32x4_t s1 = vdupq_n_f32(0.0f);
    float32x4_t s2 = vdupq_n_f32(0.0f);
    float32x4_t s3 = vdupq_n_f32(0.0f);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        int8x16_t raw = vld1q_s8(quantized + i);
        int16x8_t lo16 = vmovl_s8(vget_low_s8(raw));
        int16x8_t hi16 = vmovl_s8(vget_high_s8(raw));
        s0 = vfmaq_f32(s0, vld1q_f32(query + i), vcvtq_f32_s32(vmovl_s16(vget_low_s16(lo16))));
        s1 = vfmaq_f32(s1, vld1q_f32(query + i + 4), vcvtq_f32_s32(vmovl_s16(vget_high_s16(lo16))));
        s2 = vfmaq_f32(s2, vld1q_f32(query + i + 8), vcvtq_f32_s32(vmovl_s16(vget_low_s16(hi16))));
        s3 = vfmaq_f32(s3, vld1q_f32(query + i + 12), vcvtq_f32_s32(vmovl_s16(vget_high_s16(hi16))));
    }
    float acc = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
    for (; i < len; ++i) {
        acc += query[i] * (float)quantized[i];
    }
    return acc;
}

static void aemi_gram_f32_neon(const float *a, size_t count, size_t dims, float *out) {
    for (size_t i = 0; i < count; i += 4) {
        const size_t i_max = (i + 4 <= count) ? 4 : (count - i);
        for (size_t j = i; j < count; j += 4) {
            const size_t j_max = (j + 4 <= count) ? 4 : (count - j);
            if (i_max == 4 && j_max == 4) {
                float32x4_t c00 = vdupq_n_f32(0.0f), c01 = vdupq_n_f32(0.0f);
                float32x4_t c02 = vdupq_n_f32(0.0f), c03 = vdupq_n_f32(0.0f);
                float32x4_t c10 = vdupq_n_f32(0.0f), c11 = vdupq_n_f32(0.0f);
                float32x4_t c12 = vdupq_n_f32(0.0f), c13 = vdupq_n_f32(0.0f);
                float32x4_t c20 = vdupq_n_f32(0.0f), c21 = vdupq_n_f32(0.0f);
                float32x4_t c22 = vdupq_n_f32(0.0f), c23 = vdupq_n_f32(0.0f);
                float32x4_t c30 = vdupq_n_f32(0.0f), c31 = vdupq_n_f32(0.0f);
                float32x4_t c32 = vdupq_n_f32(0.0f), c33 = vdupq_n_f32(0.0f);
                const float *a0 = a + (i + 0) * dims, *a1 = a + (i + 1) * dims;
                const float *a2 = a + (i + 2) * dims, *a3 = a + (i + 3) * dims;
                const float *b0 = a + (j + 0) * dims, *b1 = a + (j + 1) * dims;
                const float *b2 = a + (j + 2) * dims, *b3 = a + (j + 3) * dims;
                size_t k = 0;
                for (; k + 4 <= dims; k += 4) {
                    float32x4_t va0 = vld1q_f32(a0 + k), va1 = vld1q_f32(a1 + k);
                    float32x4_t va2 = vld1q_f32(a2 + k), va3 = vld1q_f32(a3 + k);
                    float32x4_t vb0 = vld1q_f32(b0 + k), vb1 = vld1q_f32(b1 + k);
                    float32x4_t vb2 = vld1q_f32(b2 + k), vb3 = vld1q_f32(b3 + k);
                    c00 = vfmaq_f32(c00, va0, vb0); c01 = vfmaq_f32(c01, va0, vb1);
                    c02 = vfmaq_f32(c02, va0, vb2); c03 = vfmaq_f32(c03, va0, vb3);
                    c10 = vfmaq_f32(c10, va1, vb0); c11 = vfmaq_f32(c11, va1, vb1);
                    c12 = vfmaq_f32(c12, va1, vb2); c13 = vfmaq_f32(c13, va1, vb3);
                    c20 = vfmaq_f32(c20, va2, vb0); c21 = vfmaq_f32(c21, va2, vb1);
                    c22 = vfmaq_f32(c22, va2, vb2); c23 = vfmaq_f32(c23, va2, vb3);
                    c30 = vfmaq_f32(c30, va3, vb0); c31 = vfmaq_f32(c31, va3, vb1);
                    c32 = vfmaq_f32(c32, va3, vb2); c33 = vfmaq_f32(c33, va3, vb3);
                }
                out[(i + 0) * count + (j + 0)] = vaddvq_f32(c00);
                out[(i + 0) * count + (j + 1)] = vaddvq_f32(c01);
                out[(i + 0) * count + (j + 2)] = vaddvq_f32(c02);
                out[(i + 0) * count + (j + 3)] = vaddvq_f32(c03);
                out[(i + 1) * count + (j + 0)] = vaddvq_f32(c10);
                out[(i + 1) * count + (j + 1)] = vaddvq_f32(c11);
                out[(i + 1) * count + (j + 2)] = vaddvq_f32(c12);
                out[(i + 1) * count + (j + 3)] = vaddvq_f32(c13);
                out[(i + 2) * count + (j + 0)] = vaddvq_f32(c20);
                out[(i + 2) * count + (j + 1)] = vaddvq_f32(c21);
                out[(i + 2) * count + (j + 2)] = vaddvq_f32(c22);
                out[(i + 2) * count + (j + 3)] = vaddvq_f32(c23);
                out[(i + 3) * count + (j + 0)] = vaddvq_f32(c30);
                out[(i + 3) * count + (j + 1)] = vaddvq_f32(c31);
                out[(i + 3) * count + (j + 2)] = vaddvq_f32(c32);
                out[(i + 3) * count + (j + 3)] = vaddvq_f32(c33);
                for (size_t di = 0; di < 4; ++di) {
                    const float *row_a = a + (i + di) * dims;
                    const size_t dj_start = (i == j) ? di : 0;
                    for (size_t dj = dj_start; dj < 4; ++dj) {
                        const float *row_b = a + (j + dj) * dims;
                        float v = out[(i + di) * count + (j + dj)];
                        for (size_t t = k; t < dims; ++t) {
                            v += row_a[t] * row_b[t];
                        }
                        out[(i + di) * count + (j + dj)] = v;
                        out[(j + dj) * count + (i + di)] = v;
                    }
                }
            } else {
                for (size_t di = 0; di < i_max; ++di) {
                    for (size_t dj = 0; dj < j_max; ++dj) {
                        const float v = aemi_dot_f32_neon(a + (i + di) * dims, a + (j + dj) * dims, dims);
                        out[(i + di) * count + (j + dj)] = v;
                        out[(j + dj) * count + (i + di)] = v;
                    }
                }
            }
        }
    }
}

#endif  // __aarch64__

// MARK: - x86-64 SSE2 + AVX2/FMA

#if defined(__x86_64__)

static float aemi_hsum_sse(__m128 v) {
    __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(2, 3, 0, 1));
    __m128 sums = _mm_add_ps(v, shuf);
    shuf = _mm_movehl_ps(shuf, sums);
    sums = _mm_add_ss(sums, shuf);
    return _mm_cvtss_f32(sums);
}

static float aemi_dot_f32_sse2(const float *a, const float *b, size_t len) {
    __m128 s0 = _mm_setzero_ps();
    __m128 s1 = _mm_setzero_ps();
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        s0 = _mm_add_ps(s0, _mm_mul_ps(_mm_loadu_ps(a + i), _mm_loadu_ps(b + i)));
        s1 = _mm_add_ps(s1, _mm_mul_ps(_mm_loadu_ps(a + i + 4), _mm_loadu_ps(b + i + 4)));
    }
    for (; i + 4 <= len; i += 4) {
        s0 = _mm_add_ps(s0, _mm_mul_ps(_mm_loadu_ps(a + i), _mm_loadu_ps(b + i)));
    }
    float acc = aemi_hsum_sse(_mm_add_ps(s0, s1));
    for (; i < len; ++i) {
        acc += a[i] * b[i];
    }
    return acc;
}

static float aemi_l2_norm_sq_f32_sse2(const float *a, size_t len) {
    __m128 s0 = _mm_setzero_ps();
    __m128 s1 = _mm_setzero_ps();
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        __m128 v0 = _mm_loadu_ps(a + i);
        __m128 v1 = _mm_loadu_ps(a + i + 4);
        s0 = _mm_add_ps(s0, _mm_mul_ps(v0, v0));
        s1 = _mm_add_ps(s1, _mm_mul_ps(v1, v1));
    }
    for (; i + 4 <= len; i += 4) {
        __m128 v0 = _mm_loadu_ps(a + i);
        s0 = _mm_add_ps(s0, _mm_mul_ps(v0, v0));
    }
    float acc = aemi_hsum_sse(_mm_add_ps(s0, s1));
    for (; i < len; ++i) {
        acc += a[i] * a[i];
    }
    return acc;
}

static void aemi_scale_f32_sse2(float *dst, const float *src, size_t len, float scale) {
    __m128 vs = _mm_set1_ps(scale);
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        __m128 v0 = _mm_loadu_ps(src + i);
        __m128 v1 = _mm_loadu_ps(src + i + 4);
        _mm_storeu_ps(dst + i, _mm_mul_ps(v0, vs));
        _mm_storeu_ps(dst + i + 4, _mm_mul_ps(v1, vs));
    }
    for (; i + 4 <= len; i += 4) {
        _mm_storeu_ps(dst + i, _mm_mul_ps(_mm_loadu_ps(src + i), vs));
    }
    for (; i < len; ++i) {
        dst[i] = src[i] * scale;
    }
}

__attribute__((target("avx2,fma")))
static float aemi_hsum_avx2(__m256 v) {
    __m128 lo = _mm256_castps256_ps128(v);
    __m128 hi = _mm256_extractf128_ps(v, 1);
    __m128 sum = _mm_add_ps(lo, hi);
    __m128 shuf = _mm_movehdup_ps(sum);
    sum = _mm_add_ps(sum, shuf);
    shuf = _mm_movehl_ps(shuf, sum);
    sum = _mm_add_ss(sum, shuf);
    return _mm_cvtss_f32(sum);
}

__attribute__((target("avx2,fma")))
static float aemi_dot_f32_avx2(const float *a, const float *b, size_t len) {
    __m256 s0 = _mm256_setzero_ps();
    __m256 s1 = _mm256_setzero_ps();
    __m256 s2 = _mm256_setzero_ps();
    __m256 s3 = _mm256_setzero_ps();
    size_t i = 0;
    for (; i + 32 <= len; i += 32) {
        s0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i), _mm256_loadu_ps(b + i), s0);
        s1 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i + 8), _mm256_loadu_ps(b + i + 8), s1);
        s2 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i + 16), _mm256_loadu_ps(b + i + 16), s2);
        s3 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i + 24), _mm256_loadu_ps(b + i + 24), s3);
    }
    for (; i + 8 <= len; i += 8) {
        s0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i), _mm256_loadu_ps(b + i), s0);
    }
    float acc = aemi_hsum_avx2(_mm256_add_ps(_mm256_add_ps(s0, s1), _mm256_add_ps(s2, s3)));
    for (; i < len; ++i) {
        acc += a[i] * b[i];
    }
    return acc;
}

__attribute__((target("avx2,fma")))
static float aemi_l2_norm_sq_f32_avx2(const float *a, size_t len) {
    __m256 s0 = _mm256_setzero_ps();
    __m256 s1 = _mm256_setzero_ps();
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        __m256 v0 = _mm256_loadu_ps(a + i);
        __m256 v1 = _mm256_loadu_ps(a + i + 8);
        s0 = _mm256_fmadd_ps(v0, v0, s0);
        s1 = _mm256_fmadd_ps(v1, v1, s1);
    }
    for (; i + 8 <= len; i += 8) {
        __m256 v0 = _mm256_loadu_ps(a + i);
        s0 = _mm256_fmadd_ps(v0, v0, s0);
    }
    float acc = aemi_hsum_avx2(_mm256_add_ps(s0, s1));
    for (; i < len; ++i) {
        acc += a[i] * a[i];
    }
    return acc;
}

__attribute__((target("avx2,fma")))
static void aemi_scale_f32_avx2(float *dst, const float *src, size_t len, float scale) {
    __m256 vs = _mm256_set1_ps(scale);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        __m256 v0 = _mm256_loadu_ps(src + i);
        __m256 v1 = _mm256_loadu_ps(src + i + 8);
        _mm256_storeu_ps(dst + i, _mm256_mul_ps(v0, vs));
        _mm256_storeu_ps(dst + i + 8, _mm256_mul_ps(v1, vs));
    }
    for (; i + 8 <= len; i += 8) {
        _mm256_storeu_ps(dst + i, _mm256_mul_ps(_mm256_loadu_ps(src + i), vs));
    }
    for (; i < len; ++i) {
        dst[i] = src[i] * scale;
    }
}

__attribute__((target("avx2,fma")))
static float aemi_dot_i8_f32_avx2(const float *query, const int8_t *quantized, size_t len) {
    __m256 s0 = _mm256_setzero_ps();
    __m256 s1 = _mm256_setzero_ps();
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        __m128i lo8 = _mm_loadl_epi64((const __m128i *)(const void *)(quantized + i));
        __m128i hi8 = _mm_loadl_epi64((const __m128i *)(const void *)(quantized + i + 8));
        __m256 f0 = _mm256_cvtepi32_ps(_mm256_cvtepi8_epi32(lo8));
        __m256 f1 = _mm256_cvtepi32_ps(_mm256_cvtepi8_epi32(hi8));
        s0 = _mm256_fmadd_ps(_mm256_loadu_ps(query + i), f0, s0);
        s1 = _mm256_fmadd_ps(_mm256_loadu_ps(query + i + 8), f1, s1);
    }
    float acc = aemi_hsum_avx2(_mm256_add_ps(s0, s1));
    for (; i < len; ++i) {
        acc += query[i] * (float)quantized[i];
    }
    return acc;
}

__attribute__((target("avx2,fma")))
static void aemi_gram_f32_avx2(const float *a, size_t count, size_t dims, float *out) {
    for (size_t i = 0; i < count; i += 4) {
        const size_t i_max = (i + 4 <= count) ? 4 : (count - i);
        for (size_t j = i; j < count; j += 4) {
            const size_t j_max = (j + 4 <= count) ? 4 : (count - j);
            if (i_max == 4 && j_max == 4) {
                __m256 c00 = _mm256_setzero_ps(), c01 = _mm256_setzero_ps();
                __m256 c02 = _mm256_setzero_ps(), c03 = _mm256_setzero_ps();
                __m256 c10 = _mm256_setzero_ps(), c11 = _mm256_setzero_ps();
                __m256 c12 = _mm256_setzero_ps(), c13 = _mm256_setzero_ps();
                __m256 c20 = _mm256_setzero_ps(), c21 = _mm256_setzero_ps();
                __m256 c22 = _mm256_setzero_ps(), c23 = _mm256_setzero_ps();
                __m256 c30 = _mm256_setzero_ps(), c31 = _mm256_setzero_ps();
                __m256 c32 = _mm256_setzero_ps(), c33 = _mm256_setzero_ps();
                const float *a0 = a + (i + 0) * dims, *a1 = a + (i + 1) * dims;
                const float *a2 = a + (i + 2) * dims, *a3 = a + (i + 3) * dims;
                const float *b0 = a + (j + 0) * dims, *b1 = a + (j + 1) * dims;
                const float *b2 = a + (j + 2) * dims, *b3 = a + (j + 3) * dims;
                size_t k = 0;
                for (; k + 8 <= dims; k += 8) {
                    __m256 va0 = _mm256_loadu_ps(a0 + k), va1 = _mm256_loadu_ps(a1 + k);
                    __m256 va2 = _mm256_loadu_ps(a2 + k), va3 = _mm256_loadu_ps(a3 + k);
                    __m256 vb0 = _mm256_loadu_ps(b0 + k), vb1 = _mm256_loadu_ps(b1 + k);
                    __m256 vb2 = _mm256_loadu_ps(b2 + k), vb3 = _mm256_loadu_ps(b3 + k);
                    c00 = _mm256_fmadd_ps(va0, vb0, c00); c01 = _mm256_fmadd_ps(va0, vb1, c01);
                    c02 = _mm256_fmadd_ps(va0, vb2, c02); c03 = _mm256_fmadd_ps(va0, vb3, c03);
                    c10 = _mm256_fmadd_ps(va1, vb0, c10); c11 = _mm256_fmadd_ps(va1, vb1, c11);
                    c12 = _mm256_fmadd_ps(va1, vb2, c12); c13 = _mm256_fmadd_ps(va1, vb3, c13);
                    c20 = _mm256_fmadd_ps(va2, vb0, c20); c21 = _mm256_fmadd_ps(va2, vb1, c21);
                    c22 = _mm256_fmadd_ps(va2, vb2, c22); c23 = _mm256_fmadd_ps(va2, vb3, c23);
                    c30 = _mm256_fmadd_ps(va3, vb0, c30); c31 = _mm256_fmadd_ps(va3, vb1, c31);
                    c32 = _mm256_fmadd_ps(va3, vb2, c32); c33 = _mm256_fmadd_ps(va3, vb3, c33);
                }
                out[(i + 0) * count + (j + 0)] = aemi_hsum_avx2(c00);
                out[(i + 0) * count + (j + 1)] = aemi_hsum_avx2(c01);
                out[(i + 0) * count + (j + 2)] = aemi_hsum_avx2(c02);
                out[(i + 0) * count + (j + 3)] = aemi_hsum_avx2(c03);
                out[(i + 1) * count + (j + 0)] = aemi_hsum_avx2(c10);
                out[(i + 1) * count + (j + 1)] = aemi_hsum_avx2(c11);
                out[(i + 1) * count + (j + 2)] = aemi_hsum_avx2(c12);
                out[(i + 1) * count + (j + 3)] = aemi_hsum_avx2(c13);
                out[(i + 2) * count + (j + 0)] = aemi_hsum_avx2(c20);
                out[(i + 2) * count + (j + 1)] = aemi_hsum_avx2(c21);
                out[(i + 2) * count + (j + 2)] = aemi_hsum_avx2(c22);
                out[(i + 2) * count + (j + 3)] = aemi_hsum_avx2(c23);
                out[(i + 3) * count + (j + 0)] = aemi_hsum_avx2(c30);
                out[(i + 3) * count + (j + 1)] = aemi_hsum_avx2(c31);
                out[(i + 3) * count + (j + 2)] = aemi_hsum_avx2(c32);
                out[(i + 3) * count + (j + 3)] = aemi_hsum_avx2(c33);
                for (size_t di = 0; di < 4; ++di) {
                    const float *row_a = a + (i + di) * dims;
                    const size_t dj_start = (i == j) ? di : 0;
                    for (size_t dj = dj_start; dj < 4; ++dj) {
                        const float *row_b = a + (j + dj) * dims;
                        float v = out[(i + di) * count + (j + dj)];
                        for (size_t t = k; t < dims; ++t) {
                            v += row_a[t] * row_b[t];
                        }
                        out[(i + di) * count + (j + dj)] = v;
                        out[(j + dj) * count + (i + di)] = v;
                    }
                }
            } else {
                for (size_t di = 0; di < i_max; ++di) {
                    for (size_t dj = 0; dj < j_max; ++dj) {
                        const float v = aemi_dot_f32_avx2(a + (i + di) * dims, a + (j + dj) * dims, dims);
                        out[(i + di) * count + (j + dj)] = v;
                        out[(j + dj) * count + (i + di)] = v;
                    }
                }
            }
        }
    }
}

#endif  // __x86_64__

// MARK: - Dispatchers

float aemi_dot_f32(const float *a, const float *b, size_t len) {
#if defined(__aarch64__)
    if (len >= 4) {
        return aemi_dot_f32_neon(a, b, len);
    }
#elif defined(__x86_64__)
    if (len >= 8 && aemi_cpu_has(AEMI_CPU_AVX2 | AEMI_CPU_FMA)) {
        return aemi_dot_f32_avx2(a, b, len);
    }
    if (len >= 4) {
        return aemi_dot_f32_sse2(a, b, len);
    }
#endif
    return aemi_dot_f32_scalar(a, b, len);
}

float aemi_l2_norm_sq_f32(const float *a, size_t len) {
#if defined(__aarch64__)
    if (len >= 4) {
        return aemi_l2_norm_sq_f32_neon(a, len);
    }
#elif defined(__x86_64__)
    if (len >= 8 && aemi_cpu_has(AEMI_CPU_AVX2 | AEMI_CPU_FMA)) {
        return aemi_l2_norm_sq_f32_avx2(a, len);
    }
    if (len >= 4) {
        return aemi_l2_norm_sq_f32_sse2(a, len);
    }
#endif
    return aemi_l2_norm_sq_f32_scalar(a, len);
}

void aemi_scale_f32(float *dst, const float *src, size_t len, float scale) {
#if defined(__aarch64__)
    if (len >= 4) {
        aemi_scale_f32_neon(dst, src, len, scale);
        return;
    }
#elif defined(__x86_64__)
    if (len >= 8 && aemi_cpu_has(AEMI_CPU_AVX2 | AEMI_CPU_FMA)) {
        aemi_scale_f32_avx2(dst, src, len, scale);
        return;
    }
    if (len >= 4) {
        aemi_scale_f32_sse2(dst, src, len, scale);
        return;
    }
#endif
    aemi_scale_f32_scalar(dst, src, len, scale);
}

float aemi_dot_i8_f32(const float *query, const int8_t *quantized, size_t len) {
#if defined(__aarch64__)
    if (len >= 16) {
        return aemi_dot_i8_f32_neon(query, quantized, len);
    }
#elif defined(__x86_64__)
    if (len >= 16 && aemi_cpu_has(AEMI_CPU_AVX2 | AEMI_CPU_FMA)) {
        return aemi_dot_i8_f32_avx2(query, quantized, len);
    }
#endif
    return aemi_dot_i8_f32_scalar(query, quantized, len);
}

void aemi_gram_f32(const float *a, size_t count, size_t dims, float *out) {
    if (count == 0) {
        return;
    }
#if defined(__aarch64__)
    if (dims >= 4) {
        aemi_gram_f32_neon(a, count, dims, out);
        return;
    }
#elif defined(__x86_64__)
    if (dims >= 8 && aemi_cpu_has(AEMI_CPU_AVX2 | AEMI_CPU_FMA)) {
        aemi_gram_f32_avx2(a, count, dims, out);
        return;
    }
#endif
    aemi_gram_f32_scalar(a, count, dims, out);
}

// MARK: - Quantized int8 x int8 dot product (ARMv8.2 SDOT `vdotq_s32` / x86-64 AVX2 / scalar)

int32_t aemi_dot_i8_i8_scalar(const int8_t *a, const int8_t *b, size_t len) {
    int32_t acc = 0;
    for (size_t i = 0; i < len; ++i) {
        acc += (int32_t)a[i] * (int32_t)b[i];
    }
    return acc;
}

#if defined(__aarch64__)
__attribute__((target("+dotprod")))
static int32_t aemi_dot_i8_i8_sdot(const int8_t *a, const int8_t *b, size_t len) {
    int32x4_t s0 = vdupq_n_s32(0);
    int32x4_t s1 = vdupq_n_s32(0);
    int32x4_t s2 = vdupq_n_s32(0);
    int32x4_t s3 = vdupq_n_s32(0);
    size_t i = 0;
    for (; i + 64 <= len; i += 64) {
        s0 = vdotq_s32(s0, vld1q_s8(a + i), vld1q_s8(b + i));
        s1 = vdotq_s32(s1, vld1q_s8(a + i + 16), vld1q_s8(b + i + 16));
        s2 = vdotq_s32(s2, vld1q_s8(a + i + 32), vld1q_s8(b + i + 32));
        s3 = vdotq_s32(s3, vld1q_s8(a + i + 48), vld1q_s8(b + i + 48));
    }
    for (; i + 16 <= len; i += 16) {
        s0 = vdotq_s32(s0, vld1q_s8(a + i), vld1q_s8(b + i));
    }
    int32_t acc = vaddvq_s32(vaddq_s32(vaddq_s32(s0, s1), vaddq_s32(s2, s3)));
    for (; i < len; ++i) {
        acc += (int32_t)a[i] * (int32_t)b[i];
    }
    return acc;
}

static int32_t aemi_dot_i8_i8_neon(const int8_t *a, const int8_t *b, size_t len) {
    int32x4_t s0 = vdupq_n_s32(0);
    int32x4_t s1 = vdupq_n_s32(0);
    size_t i = 0;
    for (; i + 16 <= len; i += 16) {
        int8x16_t va = vld1q_s8(a + i);
        int8x16_t vb = vld1q_s8(b + i);
        int16x8_t p_lo = vmull_s8(vget_low_s8(va), vget_low_s8(vb));
        int16x8_t p_hi = vmull_s8(vget_high_s8(va), vget_high_s8(vb));
        s0 = vpadalq_s16(s0, p_lo);
        s1 = vpadalq_s16(s1, p_hi);
    }
    int32_t acc = vaddvq_s32(vaddq_s32(s0, s1));
    for (; i < len; ++i) {
        acc += (int32_t)a[i] * (int32_t)b[i];
    }
    return acc;
}
#endif

#if defined(__x86_64__)
__attribute__((target("avx2")))
static int32_t aemi_dot_i8_i8_avx2(const int8_t *a, const int8_t *b, size_t len) {
    __m256i s0 = _mm256_setzero_si256();
    __m256i s1 = _mm256_setzero_si256();
    size_t i = 0;
    for (; i + 32 <= len; i += 32) {
        __m256i va = _mm256_loadu_si256((const __m256i *)(const void *)(a + i));
        __m256i vb = _mm256_loadu_si256((const __m256i *)(const void *)(b + i));
        __m256i a_lo = _mm256_cvtepi8_epi16(_mm256_castsi256_si128(va));
        __m256i b_lo = _mm256_cvtepi8_epi16(_mm256_castsi256_si128(vb));
        __m256i a_hi = _mm256_cvtepi8_epi16(_mm256_extracti128_si256(va, 1));
        __m256i b_hi = _mm256_cvtepi8_epi16(_mm256_extracti128_si256(vb, 1));
        s0 = _mm256_add_epi32(s0, _mm256_madd_epi16(a_lo, b_lo));
        s1 = _mm256_add_epi32(s1, _mm256_madd_epi16(a_hi, b_hi));
    }
    __m256i sum = _mm256_add_epi32(s0, s1);
    __m128i sum128 = _mm_add_epi32(_mm256_castsi256_si128(sum), _mm256_extracti128_si256(sum, 1));
    sum128 = _mm_add_epi32(sum128, _mm_srli_si128(sum128, 8));
    sum128 = _mm_add_epi32(sum128, _mm_srli_si128(sum128, 4));
    int32_t acc = _mm_cvtsi128_si32(sum128);
    for (; i < len; ++i) {
        acc += (int32_t)a[i] * (int32_t)b[i];
    }
    return acc;
}
#endif

int32_t aemi_dot_i8_i8(const int8_t *a, const int8_t *b, size_t len) {
    if (a == NULL || b == NULL || len == 0) {
        return 0;
    }
#if defined(__aarch64__)
    if (len >= 16) {
        if (aemi_cpu_has(AEMI_CPU_DOTPROD)) {
            return aemi_dot_i8_i8_sdot(a, b, len);
        }
        return aemi_dot_i8_i8_neon(a, b, len);
    }
#elif defined(__x86_64__)
    if (len >= 32 && aemi_cpu_has(AEMI_CPU_AVX2)) {
        return aemi_dot_i8_i8_avx2(a, b, len);
    }
#endif
    return aemi_dot_i8_i8_scalar(a, b, len);
}

// MARK: - In-place Fast Walsh-Hadamard Transform (unnormalized, power-of-2 len) for RaBitQ rotation

void aemi_fwht_f32_scalar(float *data, size_t len) {
    if (data == NULL || len < 2 || (len & (len - 1)) != 0) {
        return;
    }
    for (size_t half = 1; half < len; half <<= 1) {
        const size_t step = half << 1;
        for (size_t base = 0; base < len; base += step) {
            for (size_t j = 0; j < half; ++j) {
                const float u = data[base + j];
                const float v = data[base + j + half];
                data[base + j] = u + v;
                data[base + j + half] = u - v;
            }
        }
    }
}

void aemi_fwht_f32(float *data, size_t len) {
    if (data == NULL || len < 2 || (len & (len - 1)) != 0) {
        return;
    }
    // Small strides (half = 1, 2) are scalar/register butterflies; half >= 4 vectorizes cleanly.
    for (size_t half = 1; half < len; half <<= 1) {
        const size_t step = half << 1;
#if defined(__aarch64__)
        if (half >= 4) {
            for (size_t base = 0; base < len; base += step) {
                for (size_t j = 0; j < half; j += 4) {
                    float32x4_t u = vld1q_f32(data + base + j);
                    float32x4_t v = vld1q_f32(data + base + j + half);
                    vst1q_f32(data + base + j, vaddq_f32(u, v));
                    vst1q_f32(data + base + j + half, vsubq_f32(u, v));
                }
            }
            continue;
        }
#elif defined(__x86_64__)
        if (half >= 4) {
            for (size_t base = 0; base < len; base += step) {
                for (size_t j = 0; j < half; j += 4) {
                    __m128 u = _mm_loadu_ps(data + base + j);
                    __m128 v = _mm_loadu_ps(data + base + j + half);
                    _mm_storeu_ps(data + base + j, _mm_add_ps(u, v));
                    _mm_storeu_ps(data + base + j + half, _mm_sub_ps(u, v));
                }
            }
            continue;
        }
#endif
        for (size_t base = 0; base < len; base += step) {
            for (size_t j = 0; j < half; ++j) {
                const float u = data[base + j];
                const float v = data[base + j + half];
                data[base + j] = u + v;
                data[base + j + half] = u - v;
            }
        }
    }
}

// MARK: - RaBitQ 4-bit query bit-plane x 1-bit corpus inner-product batch scan (Gao & Long, SIGMOD 2024/2025)
//
// Given a 4-bit quantized query laid out as 4 bit-planes (`q_planes[b * width ..< (b+1) * width]` for b in 0..3)
// and `count` 1-bit packed corpus codes of `width` bytes each, computes for every vector `v`:
//   out[v] = sum_{b=0..3} (1 << b) * popcount(q_plane[b] & corpus[v])
// Uses NEON `vandq_u8` + `vcntq_u8` + `vaddq_u8` / `vpadalq_u8` on arm64, hardware `POPCNT` on x86-64.

void aemi_rabitq_scan4_scalar(
    const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out) {
    if (q_planes == NULL || corpus == NULL || out == NULL || count == 0) {
        return;
    }
    const uint8_t *p0 = q_planes;
    const uint8_t *p1 = q_planes + width;
    const uint8_t *p2 = q_planes + width * 2;
    const uint8_t *p3 = q_planes + width * 3;
    for (size_t v = 0; v < count; ++v) {
        const uint8_t *c = corpus + v * width;
        uint32_t c0 = 0, c1 = 0, c2 = 0, c3 = 0;
        size_t i = 0;
        for (; i + 8 <= width; i += 8) {
            uint64_t cv, q0, q1, q2, q3;
            __builtin_memcpy(&cv, c + i, 8);
            __builtin_memcpy(&q0, p0 + i, 8);
            __builtin_memcpy(&q1, p1 + i, 8);
            __builtin_memcpy(&q2, p2 + i, 8);
            __builtin_memcpy(&q3, p3 + i, 8);
            c0 += (uint32_t)__builtin_popcountll(q0 & cv);
            c1 += (uint32_t)__builtin_popcountll(q1 & cv);
            c2 += (uint32_t)__builtin_popcountll(q2 & cv);
            c3 += (uint32_t)__builtin_popcountll(q3 & cv);
        }
        for (; i < width; ++i) {
            uint8_t cv = c[i];
            c0 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p0[i] & cv));
            c1 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p1[i] & cv));
            c2 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p2[i] & cv));
            c3 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p3[i] & cv));
        }
        out[v] = c0 + (c1 << 1) + (c2 << 2) + (c3 << 3);
    }
}

#if defined(__x86_64__)
__attribute__((target("sse4.2,popcnt")))
static void aemi_rabitq_scan4_sse42_impl(
    const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out) {
    if (width == 64) {
        uint64_t qp[4][8];
        for (int b = 0; b < 4; ++b) {
            __builtin_memcpy(qp[b], q_planes + (size_t)b * 64, 64);
        }
        for (size_t v = 0; v < count; ++v) {
            uint64_t d[8];
            __builtin_memcpy(d, corpus + (v << 6), 64);
            int64_t c0 = 0, c1 = 0, c2 = 0, c3 = 0;
            for (int k = 0; k < 8; ++k) {
                uint64_t dk = d[k];
                c0 += _mm_popcnt_u64(qp[0][k] & dk);
                c1 += _mm_popcnt_u64(qp[1][k] & dk);
                c2 += _mm_popcnt_u64(qp[2][k] & dk);
                c3 += _mm_popcnt_u64(qp[3][k] & dk);
            }
            out[v] = (uint32_t)(c0 + (c1 << 1) + (c2 << 2) + (c3 << 3));
        }
        return;
    }
    const uint8_t *p0 = q_planes;
    const uint8_t *p1 = q_planes + width;
    const uint8_t *p2 = q_planes + width * 2;
    const uint8_t *p3 = q_planes + width * 3;
    for (size_t v = 0; v < count; ++v) {
        const uint8_t *c = corpus + v * width;
        int64_t c0 = 0, c1 = 0, c2 = 0, c3 = 0;
        size_t i = 0;
        for (; i + 8 <= width; i += 8) {
            uint64_t cv, q0, q1, q2, q3;
            __builtin_memcpy(&cv, c + i, 8);
            __builtin_memcpy(&q0, p0 + i, 8);
            __builtin_memcpy(&q1, p1 + i, 8);
            __builtin_memcpy(&q2, p2 + i, 8);
            __builtin_memcpy(&q3, p3 + i, 8);
            c0 += _mm_popcnt_u64(q0 & cv);
            c1 += _mm_popcnt_u64(q1 & cv);
            c2 += _mm_popcnt_u64(q2 & cv);
            c3 += _mm_popcnt_u64(q3 & cv);
        }
        for (; i < width; ++i) {
            uint8_t cv = c[i];
            c0 += __builtin_popcount((unsigned)(uint8_t)(p0[i] & cv));
            c1 += __builtin_popcount((unsigned)(uint8_t)(p1[i] & cv));
            c2 += __builtin_popcount((unsigned)(uint8_t)(p2[i] & cv));
            c3 += __builtin_popcount((unsigned)(uint8_t)(p3[i] & cv));
        }
        out[v] = (uint32_t)(c0 + (c1 << 1) + (c2 << 2) + (c3 << 3));
    }
}

__attribute__((target("avx2,popcnt")))
static inline __m256i aemi_avx2_popcnt_u8(__m256i v, __m256i lut, __m256i low_mask) {
    __m256i lo = _mm256_and_si256(v, low_mask);
    __m256i hi = _mm256_and_si256(_mm256_srli_epi16(v, 4), low_mask);
    return _mm256_add_epi8(_mm256_shuffle_epi8(lut, lo), _mm256_shuffle_epi8(lut, hi));
}

__attribute__((target("avx2,popcnt")))
static inline uint64_t aemi_avx2_hsum_u8(__m256i c, __m256i zero) {
    __m256i sad = _mm256_sad_epu8(c, zero);
    __m128i sum128 = _mm_add_epi64(_mm256_castsi256_si128(sad), _mm256_extracti128_si256(sad, 1));
    return (uint64_t)_mm_cvtsi128_si64(sum128) + (uint64_t)_mm_extract_epi64(sum128, 1);
}

__attribute__((target("avx2,popcnt")))
static void aemi_rabitq_scan4_avx2_impl(
    const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out) {
    if (width != 64) {
        aemi_rabitq_scan4_sse42_impl(q_planes, corpus, width, count, out);
        return;
    }
    const __m256i lut = _mm256_setr_epi8(
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4,
        0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4);
    const __m256i low_mask = _mm256_set1_epi8(0x0F);
    const __m256i zero = _mm256_setzero_si256();
    const __m256i q0a = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 0));
    const __m256i q0b = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 32));
    const __m256i q1a = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 64));
    const __m256i q1b = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 96));
    const __m256i q2a = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 128));
    const __m256i q2b = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 160));
    const __m256i q3a = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 192));
    const __m256i q3b = _mm256_loadu_si256((const __m256i *)(const void *)(q_planes + 224));
    for (size_t v = 0; v < count; ++v) {
        const uint8_t *row = corpus + (v << 6);
        __m256i da = _mm256_loadu_si256((const __m256i *)(const void *)(row + 0));
        __m256i db = _mm256_loadu_si256((const __m256i *)(const void *)(row + 32));
        uint64_t c0 = aemi_avx2_hsum_u8(_mm256_add_epi8(
            aemi_avx2_popcnt_u8(_mm256_and_si256(q0a, da), lut, low_mask),
            aemi_avx2_popcnt_u8(_mm256_and_si256(q0b, db), lut, low_mask)), zero);
        uint64_t c1 = aemi_avx2_hsum_u8(_mm256_add_epi8(
            aemi_avx2_popcnt_u8(_mm256_and_si256(q1a, da), lut, low_mask),
            aemi_avx2_popcnt_u8(_mm256_and_si256(q1b, db), lut, low_mask)), zero);
        uint64_t c2 = aemi_avx2_hsum_u8(_mm256_add_epi8(
            aemi_avx2_popcnt_u8(_mm256_and_si256(q2a, da), lut, low_mask),
            aemi_avx2_popcnt_u8(_mm256_and_si256(q2b, db), lut, low_mask)), zero);
        uint64_t c3 = aemi_avx2_hsum_u8(_mm256_add_epi8(
            aemi_avx2_popcnt_u8(_mm256_and_si256(q3a, da), lut, low_mask),
            aemi_avx2_popcnt_u8(_mm256_and_si256(q3b, db), lut, low_mask)), zero);
        out[v] = (uint32_t)(c0 + (c1 << 1) + (c2 << 2) + (c3 << 3));
    }
}
#endif

void aemi_rabitq_scan4(
    const uint8_t *q_planes, const uint8_t *corpus, size_t width, size_t count, uint32_t *out) {
    if (q_planes == NULL || corpus == NULL || out == NULL || count == 0) {
        return;
    }
#if defined(__aarch64__)
    if (width == 64) {
        // Keep all 16 query bit-plane registers hoisted in NEON V0..V15 across the entire scan!
        const uint8x16_t q00 = vld1q_u8(q_planes + 0), q01 = vld1q_u8(q_planes + 16),
                         q02 = vld1q_u8(q_planes + 32), q03 = vld1q_u8(q_planes + 48);
        const uint8x16_t q10 = vld1q_u8(q_planes + 64), q11 = vld1q_u8(q_planes + 80),
                         q12 = vld1q_u8(q_planes + 96), q13 = vld1q_u8(q_planes + 112);
        const uint8x16_t q20 = vld1q_u8(q_planes + 128), q21 = vld1q_u8(q_planes + 144),
                         q22 = vld1q_u8(q_planes + 160), q23 = vld1q_u8(q_planes + 176);
        const uint8x16_t q30 = vld1q_u8(q_planes + 192), q31 = vld1q_u8(q_planes + 208),
                         q32 = vld1q_u8(q_planes + 224), q33 = vld1q_u8(q_planes + 240);
        for (size_t v = 0; v < count; ++v) {
            const uint8_t *c = corpus + (v << 6);
            uint8x16_t d0 = vld1q_u8(c + 0), d1 = vld1q_u8(c + 16),
                       d2 = vld1q_u8(c + 32), d3 = vld1q_u8(c + 48);
            uint8x16_t s0 = vaddq_u8(
                vaddq_u8(vcntq_u8(vandq_u8(q00, d0)), vcntq_u8(vandq_u8(q01, d1))),
                vaddq_u8(vcntq_u8(vandq_u8(q02, d2)), vcntq_u8(vandq_u8(q03, d3))));
            uint8x16_t s1 = vaddq_u8(
                vaddq_u8(vcntq_u8(vandq_u8(q10, d0)), vcntq_u8(vandq_u8(q11, d1))),
                vaddq_u8(vcntq_u8(vandq_u8(q12, d2)), vcntq_u8(vandq_u8(q13, d3))));
            uint8x16_t s2 = vaddq_u8(
                vaddq_u8(vcntq_u8(vandq_u8(q20, d0)), vcntq_u8(vandq_u8(q21, d1))),
                vaddq_u8(vcntq_u8(vandq_u8(q22, d2)), vcntq_u8(vandq_u8(q23, d3))));
            uint8x16_t s3 = vaddq_u8(
                vaddq_u8(vcntq_u8(vandq_u8(q30, d0)), vcntq_u8(vandq_u8(q31, d1))),
                vaddq_u8(vcntq_u8(vandq_u8(q32, d2)), vcntq_u8(vandq_u8(q33, d3))));
            uint32_t c0 = vaddlvq_u8(s0), c1 = vaddlvq_u8(s1), c2 = vaddlvq_u8(s2), c3 = vaddlvq_u8(s3);
            out[v] = c0 + (c1 << 1) + (c2 << 2) + (c3 << 3);
        }
        return;
    }
    if (width >= 16 && width <= 2048 * 16) {
        const uint8_t *p0 = q_planes;
        const uint8_t *p1 = q_planes + width;
        const uint8_t *p2 = q_planes + width * 2;
        const uint8_t *p3 = q_planes + width * 3;
        for (size_t v = 0; v < count; ++v) {
            const uint8_t *c = corpus + v * width;
            uint16x8_t a0 = vdupq_n_u16(0), a1 = vdupq_n_u16(0);
            uint16x8_t a2 = vdupq_n_u16(0), a3 = vdupq_n_u16(0);
            size_t i = 0;
            for (; i + 16 <= width; i += 16) {
                uint8x16_t cv = vld1q_u8(c + i);
                a0 = vpadalq_u8(a0, vcntq_u8(vandq_u8(vld1q_u8(p0 + i), cv)));
                a1 = vpadalq_u8(a1, vcntq_u8(vandq_u8(vld1q_u8(p1 + i), cv)));
                a2 = vpadalq_u8(a2, vcntq_u8(vandq_u8(vld1q_u8(p2 + i), cv)));
                a3 = vpadalq_u8(a3, vcntq_u8(vandq_u8(vld1q_u8(p3 + i), cv)));
            }
            uint32_t c0 = vaddlvq_u16(a0);
            uint32_t c1 = vaddlvq_u16(a1);
            uint32_t c2 = vaddlvq_u16(a2);
            uint32_t c3 = vaddlvq_u16(a3);
            for (; i < width; ++i) {
                uint8_t cv = c[i];
                c0 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p0[i] & cv));
                c1 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p1[i] & cv));
                c2 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p2[i] & cv));
                c3 += (uint32_t)__builtin_popcount((unsigned)(uint8_t)(p3[i] & cv));
            }
            out[v] = c0 + (c1 << 1) + (c2 << 2) + (c3 << 3);
        }
        return;
    }
#elif defined(__x86_64__)
    int isa = aemi_kernels_isa();
    if (isa >= AEMI_ISA_X86_AVX2) {
        aemi_rabitq_scan4_avx2_impl(q_planes, corpus, width, count, out);
        return;
    }
    if (isa >= AEMI_ISA_X86_SSE42) {
        aemi_rabitq_scan4_sse42_impl(q_planes, corpus, width, count, out);
        return;
    }
#endif
    aemi_rabitq_scan4_scalar(q_planes, corpus, width, count, out);
}

void aemi_row_popcount_scalar(const uint8_t *corpus, size_t width, size_t count, uint16_t *out) {
    if (corpus == NULL || out == NULL || count == 0) {
        return;
    }
    for (size_t v = 0; v < count; ++v) {
        const uint8_t *c = corpus + v * width;
        uint32_t acc = 0;
        size_t i = 0;
        for (; i + 8 <= width; i += 8) {
            uint64_t w;
            __builtin_memcpy(&w, c + i, 8);
            acc += (uint32_t)__builtin_popcountll(w);
        }
        for (; i < width; ++i) {
            acc += (uint32_t)__builtin_popcount((unsigned)c[i]);
        }
        out[v] = (uint16_t)acc;
    }
}

void aemi_row_popcount(const uint8_t *corpus, size_t width, size_t count, uint16_t *out) {
    if (corpus == NULL || out == NULL || count == 0) {
        return;
    }
#if defined(__aarch64__)
    if (width == 64) {
        for (size_t v = 0; v < count; ++v) {
            const uint8_t *c = corpus + (v << 6);
            uint8x16_t s = vaddq_u8(
                vaddq_u8(vcntq_u8(vld1q_u8(c + 0)), vcntq_u8(vld1q_u8(c + 16))),
                vaddq_u8(vcntq_u8(vld1q_u8(c + 32)), vcntq_u8(vld1q_u8(c + 48))));
            out[v] = vaddlvq_u8(s);
        }
        return;
    }
#endif
    aemi_row_popcount_scalar(corpus, width, count, out);
}
