//
//  aemi_color.c
//  CAemiKernels
//
//  Batch RGBA8 -> Björn Ottosson OKLab float32 conversion using:
//    1. Constant read-only 256-entry exact sRGB -> linear-sRGB float LUT (zero libm / zero pthread),
//    2. SIMD FMA 3x3 linear->LMS and LMS'->OKLab matrices (ARM64 NEON 4-wide / x86-64 AVX2 8-wide),
//    3. Fast bit-hack seed + 2-iteration Halley's method cube root (< 1 ULP of float32 for all x >= 0),
//       with zero libm calls and zero stack-protector buffers (Embedded Swift libc-only clean).
//

#include "CAemiKernels.h"

#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

static const float g_srgb_to_linear[256] = {
    0.0f, 0.000303526984f, 0.000607053967f, 0.000910580951f, 0.00121410793f, 0.00151763492f, 0.0018211619f, 0.00212468888f,
    0.00242821587f, 0.00273174285f, 0.00303526984f, 0.00334653576f, 0.00367650732f, 0.00402471702f, 0.00439144204f, 0.00477695348f,
    0.0051815167f, 0.00560539162f, 0.00604883302f, 0.00651209079f, 0.00699541019f, 0.00749903204f, 0.00802319299f, 0.00856812562f,
    0.0091340587f, 0.00972121732f, 0.010329823f, 0.010960094f, 0.0116122452f, 0.0122864884f, 0.0129830323f, 0.013702083f,
    0.0144438436f, 0.0152085144f, 0.0159962934f, 0.0168073758f, 0.0176419545f, 0.0185002201f, 0.019382361f, 0.0202885631f,
    0.0212190104f, 0.0221738848f, 0.0231533662f, 0.0241576324f, 0.0251868596f, 0.0262412219f, 0.0273208916f, 0.0284260395f,
    0.0295568344f, 0.0307134437f, 0.0318960331f, 0.0331047666f, 0.0343398068f, 0.0356013149f, 0.0368894504f, 0.0382043716f,
    0.0395462353f, 0.0409151969f, 0.0423114106f, 0.0437350293f, 0.0451862044f, 0.0466650863f, 0.0481718242f, 0.049706566f,
    0.0512694584f, 0.052860647f, 0.0544802764f, 0.05612849f, 0.0578054302f, 0.0595112382f, 0.0612460542f, 0.0630100177f,
    0.0648032667f, 0.0666259386f, 0.0684781698f, 0.0703600957f, 0.0722718507f, 0.0742135684f, 0.0761853815f, 0.0781874218f,
    0.0802198203f, 0.0822827071f, 0.0843762115f, 0.086500462f, 0.0886555863f, 0.0908417112f, 0.0930589628f, 0.0953074666f,
    0.0975873471f, 0.0998987282f, 0.102241733f, 0.104616484f, 0.107023103f, 0.109461711f, 0.111932428f, 0.114435374f,
    0.116970668f, 0.119538428f, 0.122138772f, 0.124771818f, 0.12743768f, 0.130136477f, 0.132868322f, 0.13563333f,
    0.138431615f, 0.141263291f, 0.144128471f, 0.147027266f, 0.14995979f, 0.152926152f, 0.155926464f, 0.158960835f,
    0.162029376f, 0.165132195f, 0.1682694f, 0.171441101f, 0.174647404f, 0.177888416f, 0.181164244f, 0.184474995f,
    0.187820772f, 0.191201683f, 0.19461783f, 0.19806932f, 0.201556254f, 0.205078736f, 0.20863687f, 0.212230757f,
    0.2158605f, 0.2195262f, 0.223227957f, 0.226965874f, 0.230740049f, 0.234550582f, 0.238397574f, 0.242281122f,
    0.246201327f, 0.250158285f, 0.254152094f, 0.258182853f, 0.262250658f, 0.266355605f, 0.270497791f, 0.274677312f,
    0.278894263f, 0.28314874f, 0.287440838f, 0.29177065f, 0.296138271f, 0.300543794f, 0.304987314f, 0.309468923f,
    0.313988713f, 0.318546778f, 0.323143209f, 0.327778098f, 0.332451536f, 0.337163615f, 0.341914425f, 0.346704056f,
    0.3515326f, 0.356400144f, 0.36130678f, 0.366252596f, 0.37123768f, 0.376262123f, 0.381326011f, 0.386429434f,
    0.391572478f, 0.396755231f, 0.40197778f, 0.407240212f, 0.412542613f, 0.417885071f, 0.42326767f, 0.428690497f,
    0.434153636f, 0.439657174f, 0.445201195f, 0.450785783f, 0.456411023f, 0.462077f, 0.467783796f, 0.473531496f,
    0.479320183f, 0.48514994f, 0.49102085f, 0.496932995f, 0.502886458f, 0.508881321f, 0.514917665f, 0.520995573f,
    0.527115126f, 0.533276404f, 0.539479489f, 0.545724461f, 0.552011402f, 0.55834039f, 0.564711506f, 0.571124829f,
    0.57758044f, 0.584078418f, 0.590618841f, 0.597201788f, 0.603827339f, 0.610495571f, 0.617206562f, 0.623960392f,
    0.630757136f, 0.637596874f, 0.644479682f, 0.651405637f, 0.658374817f, 0.665387298f, 0.672443157f, 0.67954247f,
    0.686685312f, 0.693871761f, 0.701101892f, 0.70837578f, 0.715693501f, 0.723055129f, 0.73046074f, 0.737910409f,
    0.74540421f, 0.752942217f, 0.760524505f, 0.768151147f, 0.775822218f, 0.783537792f, 0.79129794f, 0.799102738f,
    0.806952258f, 0.814846572f, 0.822785754f, 0.830769877f, 0.838799012f, 0.846873232f, 0.854992608f, 0.863157213f,
    0.871367119f, 0.879622397f, 0.887923118f, 0.896269353f, 0.904661174f, 0.913098652f, 0.921581856f, 0.930110858f,
    0.938685728f, 0.947306537f, 0.955973353f, 0.964686248f, 0.97344529f, 0.98225055f, 0.991102097f, 1.0f,
};

static inline float scalar_cbrt_pos(float x) {
    if (!(x > 0.0f)) return 0.0f;
    uint32_t ix = 0;
    memcpy(&ix, &x, sizeof(ix));
    uint32_t seed = ix / 3U + 0x2A517D47U;
    float y = 0.0f;
    memcpy(&y, &seed, sizeof(y));
    float y3 = y * y * y;
    y *= (y3 + 2.0f * x) / (2.0f * y3 + x);
    y3 = y * y * y;
    y *= (y3 + 2.0f * x) / (2.0f * y3 + x);
    return y;
}

// MARK: - Scalar reference (differential-test oracle)

void aemi_rgba8_to_oklab_f32_scalar(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
    for (size_t i = 0; i < pixel_count; ++i) {
        const size_t off = i * 4;
        const float r = g_srgb_to_linear[rgba[off]];
        const float g = g_srgb_to_linear[rgba[off + 1]];
        const float b = g_srgb_to_linear[rgba[off + 2]];

        const float l = 0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b;
        const float m = 0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b;
        const float s = 0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b;

        const float lp = scalar_cbrt_pos(l);
        const float mp = scalar_cbrt_pos(m);
        const float sp = scalar_cbrt_pos(s);

        out_l[i] = 0.2104542553f * lp + 0.7936177850f * mp - 0.0040720468f * sp;
        out_a[i] = 1.9779984951f * lp - 2.4285922050f * mp + 0.4505937099f * sp;
        out_b[i] = 0.0259040371f * lp + 0.7827717662f * mp - 0.8086757660f * sp;
    }
}

// MARK: - ARM64 NEON 4-wide implementation (register-only, no stack arrays)

#if defined(__aarch64__)
static inline float32x4_t neon_cbrt_pos(float32x4_t x) {
    const uint32x4_t nonzero = vcgtq_f32(x, vdupq_n_f32(0.0f));
    const uint32x4_t ix = vreinterpretq_u32_f32(x);
    uint32x4_t seed = vdupq_n_u32(0);
    seed = vsetq_lane_u32(vgetq_lane_u32(ix, 0) / 3U + 0x2A517D47U, seed, 0);
    seed = vsetq_lane_u32(vgetq_lane_u32(ix, 1) / 3U + 0x2A517D47U, seed, 1);
    seed = vsetq_lane_u32(vgetq_lane_u32(ix, 2) / 3U + 0x2A517D47U, seed, 2);
    seed = vsetq_lane_u32(vgetq_lane_u32(ix, 3) / 3U + 0x2A517D47U, seed, 3);
    float32x4_t y = vreinterpretq_f32_u32(seed);
    const float32x4_t two = vdupq_n_f32(2.0f);

    float32x4_t y3 = vmulq_f32(vmulq_f32(y, y), y);
    y = vmulq_f32(y, vdivq_f32(vfmaq_f32(y3, two, x), vfmaq_f32(x, two, y3)));

    y3 = vmulq_f32(vmulq_f32(y, y), y);
    y = vmulq_f32(y, vdivq_f32(vfmaq_f32(y3, two, x), vfmaq_f32(x, two, y3)));

    return vreinterpretq_f32_u32(vandq_u32(vreinterpretq_u32_f32(y), nonzero));
}

static inline float32x4_t neon_load_lut4(uint8_t a, uint8_t b, uint8_t c, uint8_t d) {
    float32x4_t v = vdupq_n_f32(g_srgb_to_linear[a]);
    v = vsetq_lane_f32(g_srgb_to_linear[b], v, 1);
    v = vsetq_lane_f32(g_srgb_to_linear[c], v, 2);
    v = vsetq_lane_f32(g_srgb_to_linear[d], v, 3);
    return v;
}

static void rgba8_to_oklab_neon_impl(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
    const float32x4_t m_lr = vdupq_n_f32(0.4122214708f);
    const float32x4_t m_lg = vdupq_n_f32(0.5363325363f);
    const float32x4_t m_lb = vdupq_n_f32(0.0514459929f);
    const float32x4_t m_mr = vdupq_n_f32(0.2119034982f);
    const float32x4_t m_mg = vdupq_n_f32(0.6806995451f);
    const float32x4_t m_mb = vdupq_n_f32(0.1073969566f);
    const float32x4_t m_sr = vdupq_n_f32(0.0883024619f);
    const float32x4_t m_sg = vdupq_n_f32(0.2817188376f);
    const float32x4_t m_sb = vdupq_n_f32(0.6299787005f);

    const float32x4_t k_ll = vdupq_n_f32(0.2104542553f);
    const float32x4_t k_lm = vdupq_n_f32(0.7936177850f);
    const float32x4_t k_ls = vdupq_n_f32(-0.0040720468f);
    const float32x4_t k_al = vdupq_n_f32(1.9779984951f);
    const float32x4_t k_am = vdupq_n_f32(-2.4285922050f);
    const float32x4_t k_as = vdupq_n_f32(0.4505937099f);
    const float32x4_t k_bl = vdupq_n_f32(0.0259040371f);
    const float32x4_t k_bm = vdupq_n_f32(0.7827717662f);
    const float32x4_t k_bs = vdupq_n_f32(-0.8086757660f);

    size_t i = 0;
    for (; i + 4 <= pixel_count; i += 4) {
        const size_t off = i * 4;
        const float32x4_t vr = neon_load_lut4(rgba[off], rgba[off + 4], rgba[off + 8], rgba[off + 12]);
        const float32x4_t vg = neon_load_lut4(rgba[off + 1], rgba[off + 5], rgba[off + 9], rgba[off + 13]);
        const float32x4_t vb = neon_load_lut4(rgba[off + 2], rgba[off + 6], rgba[off + 10], rgba[off + 14]);

        const float32x4_t l = vfmaq_f32(vfmaq_f32(vmulq_f32(m_lr, vr), m_lg, vg), m_lb, vb);
        const float32x4_t m = vfmaq_f32(vfmaq_f32(vmulq_f32(m_mr, vr), m_mg, vg), m_mb, vb);
        const float32x4_t s = vfmaq_f32(vfmaq_f32(vmulq_f32(m_sr, vr), m_sg, vg), m_sb, vb);

        const float32x4_t lp = neon_cbrt_pos(l);
        const float32x4_t mp = neon_cbrt_pos(m);
        const float32x4_t sp = neon_cbrt_pos(s);

        const float32x4_t ol = vfmaq_f32(vfmaq_f32(vmulq_f32(k_ll, lp), k_lm, mp), k_ls, sp);
        const float32x4_t oa = vfmaq_f32(vfmaq_f32(vmulq_f32(k_al, lp), k_am, mp), k_as, sp);
        const float32x4_t ob = vfmaq_f32(vfmaq_f32(vmulq_f32(k_bl, lp), k_bm, mp), k_bs, sp);

        vst1q_f32(out_l + i, ol);
        vst1q_f32(out_a + i, oa);
        vst1q_f32(out_b + i, ob);
    }

    if (i < pixel_count) {
        aemi_rgba8_to_oklab_f32_scalar(
            rgba + i * 4, pixel_count - i, out_l + i, out_a + i, out_b + i);
    }
}
#endif

// MARK: - x86-64 AVX2 8-wide implementation (register-only, no stack arrays)

#if defined(__x86_64__)
__attribute__((target("avx2")))
static inline __m256 avx2_cbrt_pos(__m256 x) {
    const __m256 zero = _mm256_setzero_ps();
    const __m256 nonzero = _mm256_cmp_ps(x, zero, _CMP_GT_OQ);
    const __m256i ix = _mm256_castps_si256(x);
    // Exact unsigned floor(ix / 3) via 32-bit multiply-high by 0x55555556 (no stack spills!).
    const __m256i magic = _mm256_set1_epi32(0x55555556);
    const __m256i bias = _mm256_set1_epi32(0x2A517D47);
    const __m256i even_q = _mm256_srli_epi64(_mm256_mul_epu32(ix, magic), 32);
    const __m256i odd_q = _mm256_mul_epu32(_mm256_srli_epi64(ix, 32), magic);
    const __m256i q = _mm256_blend_epi32(even_q, odd_q, 0xAA);
    __m256 y = _mm256_castsi256_ps(_mm256_add_epi32(q, bias));
    const __m256 two = _mm256_set1_ps(2.0f);

    for (int iter = 0; iter < 2; ++iter) {
        const __m256 y3 = _mm256_mul_ps(_mm256_mul_ps(y, y), y);
        const __m256 num = _mm256_add_ps(y3, _mm256_mul_ps(two, x));
        const __m256 den = _mm256_add_ps(_mm256_mul_ps(two, y3), x);
        y = _mm256_mul_ps(y, _mm256_div_ps(num, den));
    }
    return _mm256_and_ps(y, nonzero);
}

__attribute__((target("avx2")))
static void rgba8_to_oklab_avx2_impl(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
    const __m256 m_lr = _mm256_set1_ps(0.4122214708f);
    const __m256 m_lg = _mm256_set1_ps(0.5363325363f);
    const __m256 m_lb = _mm256_set1_ps(0.0514459929f);
    const __m256 m_mr = _mm256_set1_ps(0.2119034982f);
    const __m256 m_mg = _mm256_set1_ps(0.6806995451f);
    const __m256 m_mb = _mm256_set1_ps(0.1073969566f);
    const __m256 m_sr = _mm256_set1_ps(0.0883024619f);
    const __m256 m_sg = _mm256_set1_ps(0.2817188376f);
    const __m256 m_sb = _mm256_set1_ps(0.6299787005f);

    const __m256 k_ll = _mm256_set1_ps(0.2104542553f);
    const __m256 k_lm = _mm256_set1_ps(0.7936177850f);
    const __m256 k_ls = _mm256_set1_ps(-0.0040720468f);
    const __m256 k_al = _mm256_set1_ps(1.9779984951f);
    const __m256 k_am = _mm256_set1_ps(-2.4285922050f);
    const __m256 k_as = _mm256_set1_ps(0.4505937099f);
    const __m256 k_bl = _mm256_set1_ps(0.0259040371f);
    const __m256 k_bm = _mm256_set1_ps(0.7827717662f);
    const __m256 k_bs = _mm256_set1_ps(-0.8086757660f);

    size_t i = 0;
    for (; i + 8 <= pixel_count; i += 8) {
        const size_t off = i * 4;
        const __m256 vr = _mm256_setr_ps(
            g_srgb_to_linear[rgba[off]],      g_srgb_to_linear[rgba[off + 4]],
            g_srgb_to_linear[rgba[off + 8]],  g_srgb_to_linear[rgba[off + 12]],
            g_srgb_to_linear[rgba[off + 16]], g_srgb_to_linear[rgba[off + 20]],
            g_srgb_to_linear[rgba[off + 24]], g_srgb_to_linear[rgba[off + 28]]);
        const __m256 vg = _mm256_setr_ps(
            g_srgb_to_linear[rgba[off + 1]],  g_srgb_to_linear[rgba[off + 5]],
            g_srgb_to_linear[rgba[off + 9]],  g_srgb_to_linear[rgba[off + 13]],
            g_srgb_to_linear[rgba[off + 17]], g_srgb_to_linear[rgba[off + 21]],
            g_srgb_to_linear[rgba[off + 25]], g_srgb_to_linear[rgba[off + 29]]);
        const __m256 vb = _mm256_setr_ps(
            g_srgb_to_linear[rgba[off + 2]],  g_srgb_to_linear[rgba[off + 6]],
            g_srgb_to_linear[rgba[off + 10]], g_srgb_to_linear[rgba[off + 14]],
            g_srgb_to_linear[rgba[off + 18]], g_srgb_to_linear[rgba[off + 22]],
            g_srgb_to_linear[rgba[off + 26]], g_srgb_to_linear[rgba[off + 30]]);

        const __m256 l = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(m_lr, vr), _mm256_mul_ps(m_lg, vg)), _mm256_mul_ps(m_lb, vb));
        const __m256 m = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(m_mr, vr), _mm256_mul_ps(m_mg, vg)), _mm256_mul_ps(m_mb, vb));
        const __m256 s = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(m_sr, vr), _mm256_mul_ps(m_sg, vg)), _mm256_mul_ps(m_sb, vb));

        const __m256 lp = avx2_cbrt_pos(l);
        const __m256 mp = avx2_cbrt_pos(m);
        const __m256 sp = avx2_cbrt_pos(s);

        const __m256 ol = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(k_ll, lp), _mm256_mul_ps(k_lm, mp)), _mm256_mul_ps(k_ls, sp));
        const __m256 oa = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(k_al, lp), _mm256_mul_ps(k_am, mp)), _mm256_mul_ps(k_as, sp));
        const __m256 ob = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(k_bl, lp), _mm256_mul_ps(k_bm, mp)), _mm256_mul_ps(k_bs, sp));

        _mm256_storeu_ps(out_l + i, ol);
        _mm256_storeu_ps(out_a + i, oa);
        _mm256_storeu_ps(out_b + i, ob);
    }

    if (i < pixel_count) {
        aemi_rgba8_to_oklab_f32_scalar(
            rgba + i * 4, pixel_count - i, out_l + i, out_a + i, out_b + i);
    }
}
#endif

// MARK: - Self-guarding named backends & runtime dispatch

void aemi_rgba8_to_oklab_f32_neon(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
#if defined(__aarch64__)
    rgba8_to_oklab_neon_impl(rgba, pixel_count, out_l, out_a, out_b);
#else
    aemi_rgba8_to_oklab_f32_scalar(rgba, pixel_count, out_l, out_a, out_b);
#endif
}

void aemi_rgba8_to_oklab_f32_avx2(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
#if defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        rgba8_to_oklab_avx2_impl(rgba, pixel_count, out_l, out_a, out_b);
        return;
    }
    aemi_rgba8_to_oklab_f32_scalar(rgba, pixel_count, out_l, out_a, out_b);
#else
    aemi_rgba8_to_oklab_f32_scalar(rgba, pixel_count, out_l, out_a, out_b);
#endif
}

void aemi_rgba8_to_oklab_f32(
    const uint8_t *rgba, size_t pixel_count, float *out_l, float *out_a, float *out_b) {
#if defined(__aarch64__)
    rgba8_to_oklab_neon_impl(rgba, pixel_count, out_l, out_a, out_b);
#elif defined(__x86_64__)
    if (aemi_kernels_isa() >= AEMI_ISA_X86_AVX2) {
        rgba8_to_oklab_avx2_impl(rgba, pixel_count, out_l, out_a, out_b);
        return;
    }
    aemi_rgba8_to_oklab_f32_scalar(rgba, pixel_count, out_l, out_a, out_b);
#else
    aemi_rgba8_to_oklab_f32_scalar(rgba, pixel_count, out_l, out_a, out_b);
#endif
}
