//
//  dudect-crypto.c
//  Aemi — Statistical Constant-Time Timing Side-Channel Harness (Welch's t-test)
//
//  Follows Reparaz, Balasch & Verbauwhede (DATE 2017, "Dude, is my code constant time?"):
//  interleaves randomly ordered Class-0 vs Class-1 trials, measures high-resolution ticks,
//  trims extreme OS-preemption outliers (top 5%), and computes Welch's t-statistic.
//  `|t| < 4.5` indicates no statistically detectable timing difference between secret classes.
//

#include "CAemiAEAD.h"
#include "CAemiArgon2.h"
#include "CAemiCPU.h"
#include "CAemiKernels.h"
#include "CAemiMLKEM.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <mach/mach_time.h>
static inline uint64_t ticks_now(void) {
    return mach_continuous_time();
}
#elif defined(__aarch64__)
static inline uint64_t ticks_now(void) {
    uint64_t v;
    __asm__ __volatile__("isb; mrs %0, cntvct_el0" : "=r"(v));
    return v;
}
#else
#include <time.h>
static inline uint64_t ticks_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}
#endif

static uint64_t rng_state = 0x243f6a8885a308d3ULL;
static inline uint64_t rng_next(void) {
    uint64_t x = rng_state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    rng_state = x;
    return x * 0x2545F4914F6CDD1DULL;
}

static int cmp_u64(const void *a, const void *b) {
    const uint64_t x = *(const uint64_t *)a;
    const uint64_t y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

typedef struct {
    double mean;
    double var;
    size_t n;
} stats_t;

static stats_t trimmed_stats(uint64_t *vals, size_t n, uint64_t cap) {
    double sum = 0.0, sum2 = 0.0;
    size_t k = 0;
    for (size_t i = 0; i < n; i++) {
        if (vals[i] <= cap) {
            double v = (double)vals[i];
            sum += v;
            sum2 += v * v;
            k++;
        }
    }
    stats_t s = {0.0, 0.0, k};
    if (k > 1) {
        s.mean = sum / (double)k;
        s.var = (sum2 - (sum * sum) / (double)k) / (double)(k - 1);
    }
    return s;
}

typedef void (*trial_fn)(int cls, void *ctx);

static volatile uint64_t sink_val = 0;

static int run_dudect(const char *name, size_t n_trials, int inner_reps, trial_fn fn, void *ctx) {
    uint64_t *c0 = (uint64_t *)malloc(n_trials * sizeof(uint64_t));
    uint64_t *c1 = (uint64_t *)malloc(n_trials * sizeof(uint64_t));
    uint64_t *all = (uint64_t *)malloc(n_trials * sizeof(uint64_t));
    size_t n0 = 0, n1 = 0;

    // Warmup
    for (int w = 0; w < 500; w++) {
        fn(w & 1, ctx);
    }

    for (size_t i = 0; i < n_trials; i++) {
        int cls = (int)(rng_next() & 1ULL);
        uint64_t t0 = ticks_now();
        for (int r = 0; r < inner_reps; r++) {
            fn(cls, ctx);
        }
        uint64_t dt = ticks_now() - t0;
        all[i] = dt;
        if (cls == 0) {
            c0[n0++] = dt;
        } else {
            c1[n1++] = dt;
        }
    }

    // Trim top 5% OS scheduler/interrupt outliers (standard dudect percentile cropping)
    qsort(all, n_trials, sizeof(uint64_t), cmp_u64);
    uint64_t p95 = all[(size_t)(0.95 * (double)n_trials)];
    stats_t s0 = trimmed_stats(c0, n0, p95);
    stats_t s1 = trimmed_stats(c1, n1, p95);

    double denom = sqrt(s0.var / (double)s0.n + s1.var / (double)s1.n);
    double t = (denom > 0.0) ? fabs(s0.mean - s1.mean) / denom : 0.0;
    int pass = (t < 4.5);
    printf("%-42s |t| = %5.2f  (mean0=%7.1f mean1=%7.1f, n=%zu/%zu)  [%s]\n",
           name, t, s0.mean, s1.mean, s0.n, s1.n, pass ? "PASS" : "WARN");

    free(c0);
    free(c1);
    free(all);
    return pass ? 0 : 1;
}

// 1. ML-KEM-768 decaps: valid ciphertext vs tampered ciphertext (implicit rejection)
typedef struct {
    uint8_t dk[AEMI_MLKEM768_DK_BYTES];
    uint8_t ct_valid[AEMI_MLKEM768_CT_BYTES];
    uint8_t ct_bad[AEMI_MLKEM768_CT_BYTES];
} mlkem_ctx_t;

static void trial_mlkem_decaps(int cls, void *p) {
    mlkem_ctx_t *c = (mlkem_ctx_t *)p;
    uint8_t ss[32];
    int rc = aemi_mlkem_decaps(
        AEMI_MLKEM_768, ss, cls ? c->ct_bad : c->ct_valid,
        AEMI_MLKEM768_CT_BYTES, c->dk, AEMI_MLKEM768_DK_BYTES, AEMI_MLKEM_FASTEST
    );
    sink_val ^= (uint64_t)ss[0] ^ (uint64_t)rc;
}

// 2. Constant-time equal functions (equal vs byte-0 diff)
typedef struct {
    uint8_t a[64];
    uint8_t b_eq[64];
    uint8_t b_diff0[64];
} eq_ctx_t;

static void trial_mlkem_eq(int cls, void *p) {
    eq_ctx_t *c = (eq_ctx_t *)p;
    sink_val ^= (uint64_t)aemi_mlkem_equal(c->a, cls ? c->b_diff0 : c->b_eq, 64);
}
static void trial_aead_eq(int cls, void *p) {
    eq_ctx_t *c = (eq_ctx_t *)p;
    sink_val ^= (uint64_t)aemi_aead_equal(c->a, cls ? c->b_diff0 : c->b_eq, 64);
}
static void trial_argon2_eq(int cls, void *p) {
    eq_ctx_t *c = (eq_ctx_t *)p;
    sink_val ^= (uint64_t)aemi_crypto_equal(c->a, cls ? c->b_diff0 : c->b_eq, 64);
}
static void trial_kernels_eq(int cls, void *p) {
    eq_ctx_t *c = (eq_ctx_t *)p;
    sink_val ^= (uint64_t)aemi_ct_memeq(c->a, cls ? c->b_diff0 : c->b_eq, 64);
}

// 3. AES-128-GCM open: tag mismatch at byte 0 vs tag mismatch at byte 15
typedef struct {
    aemi_aes_gcm_ctx_t aes;
    uint8_t key[32];
    uint8_t nonce[12];
    uint8_t aad[24];
    uint8_t ct[1200];
    uint8_t tag_bad0[16];
    uint8_t tag_bad15[16];
    uint8_t cc_ct[1200];
    uint8_t cc_tag_bad0[16];
    uint8_t cc_tag_bad15[16];
} aead_ctx_t;

static void trial_aes_gcm_open_tag(int cls, void *p) {
    aead_ctx_t *c = (aead_ctx_t *)p;
    uint8_t out[1200];
    int rc = aemi_aes_gcm_open(
        &c->aes, c->nonce, c->aad, sizeof(c->aad), c->ct, sizeof(c->ct),
        cls ? c->tag_bad15 : c->tag_bad0, out
    );
    sink_val ^= (uint64_t)rc ^ (uint64_t)out[0];
}

static void trial_chacha_open_tag(int cls, void *p) {
    aead_ctx_t *c = (aead_ctx_t *)p;
    uint8_t out[1200];
    int rc = aemi_chacha20_poly1305_open(
        c->key, c->nonce, c->aad, sizeof(c->aad), c->cc_ct, sizeof(c->cc_ct),
        cls ? c->cc_tag_bad15 : c->cc_tag_bad0, out, AEMI_AEAD_FASTEST
    );
    sink_val ^= (uint64_t)rc ^ (uint64_t)out[0];
}

int main(void) {
    printf("=== Aemi dudect Welch's t-test Timing Side-Channel Suite (|t| < 4.5 = constant-time) ===\n");
    int fails = 0;

    mlkem_ctx_t mctx;
    uint8_t seed[64], coins[32], ek[AEMI_MLKEM768_EK_BYTES], ss[32];
    for (int i = 0; i < 64; i++) seed[i] = (uint8_t)(i * 19 + 7);
    for (int i = 0; i < 32; i++) coins[i] = (uint8_t)(i * 31 + 3);
    aemi_mlkem_keygen_derand(AEMI_MLKEM_768, ek, sizeof(ek), mctx.dk, sizeof(mctx.dk), seed, AEMI_MLKEM_FASTEST);
    aemi_mlkem_encaps_derand(AEMI_MLKEM_768, mctx.ct_valid, sizeof(mctx.ct_valid), ss, ek, sizeof(ek), coins, AEMI_MLKEM_FASTEST);
    memcpy(mctx.ct_bad, mctx.ct_valid, sizeof(mctx.ct_valid));
    mctx.ct_bad[0] ^= 0x80u;
    fails += run_dudect("ML-KEM-768 decaps (valid vs tampered)", 20000, 1, trial_mlkem_decaps, &mctx);

    eq_ctx_t ectx;
    for (int i = 0; i < 64; i++) ectx.a[i] = ectx.b_eq[i] = ectx.b_diff0[i] = (uint8_t)(i * 13 + 5);
    ectx.b_diff0[0] ^= 0x01u;
    fails += run_dudect("aemi_mlkem_equal (64B eq vs byte0 diff)", 40000, 16, trial_mlkem_eq, &ectx);
    fails += run_dudect("aemi_aead_equal  (64B eq vs byte0 diff)", 40000, 16, trial_aead_eq, &ectx);
    fails += run_dudect("aemi_crypto_equal (64B eq vs byte0 diff)", 40000, 16, trial_argon2_eq, &ectx);
    fails += run_dudect("aemi_ct_memeq    (64B eq vs byte0 diff)", 40000, 16, trial_kernels_eq, &ectx);

    aead_ctx_t actx;
    for (int i = 0; i < 32; i++) actx.key[i] = (uint8_t)(i + 1);
    for (int i = 0; i < 12; i++) actx.nonce[i] = (uint8_t)(i + 10);
    for (int i = 0; i < 24; i++) actx.aad[i] = (uint8_t)(i + 20);
    uint8_t pt[1200];
    for (int i = 0; i < 1200; i++) pt[i] = (uint8_t)(i & 0xff);
    aemi_aes_gcm_init(&actx.aes, actx.key, 16, AEMI_AEAD_FASTEST);
    uint8_t tag[16];
    aemi_aes_gcm_seal(&actx.aes, actx.nonce, actx.aad, sizeof(actx.aad), pt, sizeof(pt), actx.ct, tag);
    memcpy(actx.tag_bad0, tag, 16); actx.tag_bad0[0] ^= 0x01u;
    memcpy(actx.tag_bad15, tag, 16); actx.tag_bad15[15] ^= 0x01u;
    fails += run_dudect("AES-128-GCM open (tag0 vs tag15 diff)", 30000, 4, trial_aes_gcm_open_tag, &actx);

    aemi_chacha20_poly1305_seal(actx.key, actx.nonce, actx.aad, sizeof(actx.aad), pt, sizeof(pt), actx.cc_ct, tag, AEMI_AEAD_FASTEST);
    memcpy(actx.cc_tag_bad0, tag, 16); actx.cc_tag_bad0[0] ^= 0x01u;
    memcpy(actx.cc_tag_bad15, tag, 16); actx.cc_tag_bad15[15] ^= 0x01u;
    fails += run_dudect("ChaCha20-Poly1305 open (tag0 vs tag15)", 20000, 2, trial_chacha_open_tag, &actx);

    aemi_aes_gcm_wipe(&actx.aes);
    printf("=== Summary: %d/%d constant-time checks within |t| < 4.5 ===\n", 7 - fails, 7);
    return fails == 0 ? 0 : 1;
}
