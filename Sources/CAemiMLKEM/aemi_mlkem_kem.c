//
//  aemi_mlkem_kem.c
//  CAemiMLKEM
//
//  FIPS 203 K-PKE and ML-KEM (512 / 768 / 1024): KeyGen_internal, Encaps_internal, Decaps_internal.
//  Uses multi-way parallel Keccak-f[1600] (2-way NEON+SHA3 on ARM64, 4-way AVX2 on x86-64) for
//  Matrix A generation and PRF CBD noise sampling, PSTATE.DIT scoping, strict §7.2/§7.3 validation,
//  constant-time implicit rejection, and stack wiping.
//

#include "aemi_mlkem_internal.h"

#include <CAemiCPU.h>
#include <string.h>

typedef struct {
    size_t k;
    size_t eta1;
    size_t du;
    size_t dv;
    size_t ek_bytes;
    size_t dk_bytes;
    size_t ct_bytes;
} mlkem_params_t;

static int get_params(int variant, mlkem_params_t *out) {
    switch (variant) {
    case AEMI_MLKEM_512:
        out->k = 2u; out->eta1 = 3u; out->du = 10u; out->dv = 4u;
        out->ek_bytes = AEMI_MLKEM512_EK_BYTES;
        out->dk_bytes = AEMI_MLKEM512_DK_BYTES;
        out->ct_bytes = AEMI_MLKEM512_CT_BYTES;
        return 1;
    case AEMI_MLKEM_768:
        out->k = 3u; out->eta1 = 2u; out->du = 10u; out->dv = 4u;
        out->ek_bytes = AEMI_MLKEM768_EK_BYTES;
        out->dk_bytes = AEMI_MLKEM768_DK_BYTES;
        out->ct_bytes = AEMI_MLKEM768_CT_BYTES;
        return 1;
    case AEMI_MLKEM_1024:
        out->k = 4u; out->eta1 = 2u; out->du = 11u; out->dv = 5u;
        out->ek_bytes = AEMI_MLKEM1024_EK_BYTES;
        out->dk_bytes = AEMI_MLKEM1024_DK_BYTES;
        out->ct_bytes = AEMI_MLKEM1024_CT_BYTES;
        return 1;
    default:
        return 0;
    }
}

static inline void store64_le_kem(uint8_t *p, uint64_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8u);
    p[2] = (uint8_t)(v >> 16u);
    p[3] = (uint8_t)(v >> 24u);
    p[4] = (uint8_t)(v >> 32u);
    p[5] = (uint8_t)(v >> 40u);
    p[6] = (uint8_t)(v >> 48u);
    p[7] = (uint8_t)(v >> 56u);
}

static void squeeze_rate_bytes(uint8_t *out, const uint64_t st[25], size_t rate) {
    for (size_t i = 0u; i < rate / 8u; i++) {
        store64_le_kem(out + 8u * i, st[i]);
    }
}

/// Samples a single polynomial of Matrix A via SHAKE128(rho || x || y).
static void sample_matrix_entry_1x(aemi_mlkem_poly_t *a, const uint8_t rho[32], uint8_t x, uint8_t y) {
    uint8_t extseed[34];
    memcpy(extseed, rho, 32u);
    extseed[32] = x;
    extseed[33] = y;

    aemi_keccak_state_t st;
    aemi_shake128_absorb_once(&st, extseed, sizeof(extseed));

    uint8_t buf[3u * AEMI_KECCAK_RATE_SHAKE128];
    aemi_shake128_squeezeblocks(buf, 3u, &st);
    size_t ctr = aemi_mlkem_rej_uniform(a->coeffs, AEMI_MLKEM_N, buf, sizeof(buf));
    while (ctr < AEMI_MLKEM_N) {
        aemi_shake128_squeezeblocks(buf, 1u, &st);
        ctr += aemi_mlkem_rej_uniform(a->coeffs + ctr, AEMI_MLKEM_N - ctr, buf, AEMI_KECCAK_RATE_SHAKE128);
    }
}

/// Samples two Matrix A entries simultaneously using 2-way parallel Keccak-f[1600].
static void sample_matrix_entry_2x(
    aemi_mlkem_poly_t *a0, uint8_t x0, uint8_t y0,
    aemi_mlkem_poly_t *a1, uint8_t x1, uint8_t y1,
    const uint8_t rho[32],
    int backend
) {
    uint8_t s0[34], s1[34];
    memcpy(s0, rho, 32u); s0[32] = x0; s0[33] = y0;
    memcpy(s1, rho, 32u); s1[32] = x1; s1[33] = y1;

    aemi_keccak_state_t st0, st1;
    aemi_shake128_absorb_once(&st0, s0, 34u);
    aemi_shake128_absorb_once(&st1, s1, 34u);

    uint8_t buf0[3u * AEMI_KECCAK_RATE_SHAKE128];
    uint8_t buf1[3u * AEMI_KECCAK_RATE_SHAKE128];
    for (size_t blk = 0u; blk < 3u; blk++) {
        aemi_keccak_f1600_x2(st0.s, st1.s, backend);
        squeeze_rate_bytes(buf0 + blk * AEMI_KECCAK_RATE_SHAKE128, st0.s, AEMI_KECCAK_RATE_SHAKE128);
        squeeze_rate_bytes(buf1 + blk * AEMI_KECCAK_RATE_SHAKE128, st1.s, AEMI_KECCAK_RATE_SHAKE128);
    }
    size_t c0 = aemi_mlkem_rej_uniform(a0->coeffs, AEMI_MLKEM_N, buf0, sizeof(buf0));
    size_t c1 = aemi_mlkem_rej_uniform(a1->coeffs, AEMI_MLKEM_N, buf1, sizeof(buf1));
    while (c0 < AEMI_MLKEM_N) {
        aemi_shake128_squeezeblocks(buf0, 1u, &st0);
        c0 += aemi_mlkem_rej_uniform(a0->coeffs + c0, AEMI_MLKEM_N - c0, buf0, AEMI_KECCAK_RATE_SHAKE128);
    }
    while (c1 < AEMI_MLKEM_N) {
        aemi_shake128_squeezeblocks(buf1, 1u, &st1);
        c1 += aemi_mlkem_rej_uniform(a1->coeffs + c1, AEMI_MLKEM_N - c1, buf1, AEMI_KECCAK_RATE_SHAKE128);
    }
}

/// Samples four Matrix A entries simultaneously using 4-way parallel Keccak-f[1600].
static void sample_matrix_entry_4x(
    aemi_mlkem_poly_t *a[4], const uint8_t xs[4], const uint8_t ys[4],
    const uint8_t rho[32],
    int backend
) {
    aemi_keccak_state_t st[4];
    for (size_t idx = 0u; idx < 4u; idx++) {
        uint8_t ext[34];
        memcpy(ext, rho, 32u);
        ext[32] = xs[idx];
        ext[33] = ys[idx];
        aemi_shake128_absorb_once(&st[idx], ext, 34u);
    }

    uint8_t buf[4][3u * AEMI_KECCAK_RATE_SHAKE128];
    for (size_t blk = 0u; blk < 3u; blk++) {
        aemi_keccak_f1600_x4(st[0].s, st[1].s, st[2].s, st[3].s, backend);
        for (size_t idx = 0u; idx < 4u; idx++) {
            squeeze_rate_bytes(buf[idx] + blk * AEMI_KECCAK_RATE_SHAKE128, st[idx].s, AEMI_KECCAK_RATE_SHAKE128);
        }
    }
    for (size_t idx = 0u; idx < 4u; idx++) {
        size_t ctr = aemi_mlkem_rej_uniform(a[idx]->coeffs, AEMI_MLKEM_N, buf[idx], sizeof(buf[idx]));
        while (ctr < AEMI_MLKEM_N) {
            aemi_shake128_squeezeblocks(buf[idx], 1u, &st[idx]);
            ctr += aemi_mlkem_rej_uniform(
                a[idx]->coeffs + ctr, AEMI_MLKEM_N - ctr, buf[idx], AEMI_KECCAK_RATE_SHAKE128
            );
        }
    }
}

/// Generates k x k matrix A (or A^T if `transposed != 0`) using the widest parallel Keccak available.
static void gen_matrix(
    aemi_mlkem_poly_t mat[AEMI_MLKEM_MAX_K][AEMI_MLKEM_MAX_K],
    const uint8_t rho[32],
    size_t k,
    int transposed,
    int backend
) {
    aemi_mlkem_poly_t *ptrs[AEMI_MLKEM_MAX_K * AEMI_MLKEM_MAX_K];
    uint8_t xs[AEMI_MLKEM_MAX_K * AEMI_MLKEM_MAX_K];
    uint8_t ys[AEMI_MLKEM_MAX_K * AEMI_MLKEM_MAX_K];
    size_t total = 0u;
    for (size_t i = 0u; i < k; i++) {
        for (size_t j = 0u; j < k; j++) {
            ptrs[total] = &mat[i][j];
            // FIPS 203 Alg. 13: A[i][j] = SampleNTT(rho || j || i). Transposed swaps (j, i) -> (i, j).
            xs[total] = (uint8_t)(transposed ? i : j);
            ys[total] = (uint8_t)(transposed ? j : i);
            total++;
        }
    }

    size_t idx = 0u;
    if (backend == AEMI_MLKEM_AVX2) {
        while (idx + 4u <= total) {
            sample_matrix_entry_4x(&ptrs[idx], &xs[idx], &ys[idx], rho, backend);
            idx += 4u;
        }
    }
    if (backend == AEMI_MLKEM_NEON_SHA3 || backend == AEMI_MLKEM_AVX2) {
        while (idx + 2u <= total) {
            sample_matrix_entry_2x(
                ptrs[idx], xs[idx], ys[idx],
                ptrs[idx + 1u], xs[idx + 1u], ys[idx + 1u],
                rho, backend
            );
            idx += 2u;
        }
    }
    while (idx < total) {
        sample_matrix_entry_1x(ptrs[idx], rho, xs[idx], ys[idx]);
        idx++;
    }
}

/// Samples a noise polynomial via PRF(sigma, nonce) = SHAKE256(sigma || nonce) + CBD_{eta}.
static void sample_noise_1x(aemi_mlkem_poly_t *r, const uint8_t sigma[32], uint8_t nonce, size_t eta) {
    uint8_t ext[33];
    uint8_t buf[192];
    memcpy(ext, sigma, 32u);
    ext[32] = nonce;
    if (eta == 3u) {
        aemi_shake256(buf, 192u, ext, 33u);
        aemi_mlkem_cbd3(r->coeffs, buf);
    } else {
        aemi_shake256(buf, 128u, ext, 33u);
        aemi_mlkem_cbd2(r->coeffs, buf);
    }
    aemi_mlkem_wipe(ext, sizeof(ext));
    aemi_mlkem_wipe(buf, sizeof(buf));
}

/// Samples two CBD noise polynomials simultaneously via 2-way parallel Keccak-f[1600].
static void sample_noise_2x(
    aemi_mlkem_poly_t *r0, uint8_t n0,
    aemi_mlkem_poly_t *r1, uint8_t n1,
    const uint8_t sigma[32],
    size_t eta,
    int backend
) {
    uint8_t e0[33], e1[33];
    memcpy(e0, sigma, 32u); e0[32] = n0;
    memcpy(e1, sigma, 32u); e1[32] = n1;

    aemi_keccak_state_t st0, st1;
    aemi_shake256_absorb_once(&st0, e0, 33u);
    aemi_shake256_absorb_once(&st1, e1, 33u);

    uint8_t b0[2u * AEMI_KECCAK_RATE_SHAKE256];
    uint8_t b1[2u * AEMI_KECCAK_RATE_SHAKE256];
    const size_t nblocks = (eta == 3u) ? 2u : 1u;
    for (size_t blk = 0u; blk < nblocks; blk++) {
        aemi_keccak_f1600_x2(st0.s, st1.s, backend);
        squeeze_rate_bytes(b0 + blk * AEMI_KECCAK_RATE_SHAKE256, st0.s, AEMI_KECCAK_RATE_SHAKE256);
        squeeze_rate_bytes(b1 + blk * AEMI_KECCAK_RATE_SHAKE256, st1.s, AEMI_KECCAK_RATE_SHAKE256);
    }
    if (eta == 3u) {
        aemi_mlkem_cbd3(r0->coeffs, b0);
        aemi_mlkem_cbd3(r1->coeffs, b1);
    } else {
        aemi_mlkem_cbd2(r0->coeffs, b0);
        aemi_mlkem_cbd2(r1->coeffs, b1);
    }
    aemi_mlkem_wipe(e0, sizeof(e0));
    aemi_mlkem_wipe(e1, sizeof(e1));
    aemi_mlkem_wipe(&st0, sizeof(st0));
    aemi_mlkem_wipe(&st1, sizeof(st1));
    aemi_mlkem_wipe(b0, sizeof(b0));
    aemi_mlkem_wipe(b1, sizeof(b1));
}

static void sample_noise_vec(
    aemi_mlkem_poly_t vec[AEMI_MLKEM_MAX_K],
    const uint8_t sigma[32],
    uint8_t base_nonce,
    size_t count,
    size_t eta,
    int backend
) {
    size_t i = 0u;
    if (backend == AEMI_MLKEM_NEON_SHA3 || backend == AEMI_MLKEM_AVX2) {
        while (i + 2u <= count) {
            sample_noise_2x(
                &vec[i], (uint8_t)(base_nonce + i),
                &vec[i + 1u], (uint8_t)(base_nonce + i + 1u),
                sigma, eta, backend
            );
            i += 2u;
        }
    }
    while (i < count) {
        sample_noise_1x(&vec[i], sigma, (uint8_t)(base_nonce + i), eta);
        i++;
    }
}

static void polyvec_basemul_acc(
    aemi_mlkem_poly_t *out,
    const aemi_mlkem_poly_t a[AEMI_MLKEM_MAX_K],
    const aemi_mlkem_poly_t b[AEMI_MLKEM_MAX_K],
    size_t k,
    int backend
) {
    aemi_mlkem_basemul_acc_resolved(out->coeffs, a[0].coeffs, b[0].coeffs, 0, backend);
    for (size_t i = 1u; i < k; i++) {
        aemi_mlkem_basemul_acc_resolved(out->coeffs, a[i].coeffs, b[i].coeffs, 1, backend);
    }
    aemi_mlkem_poly_reduce(out->coeffs, backend);
}

static void kpke_encrypt(
    uint8_t *ct,
    const uint8_t m[32],
    const aemi_mlkem_poly_t t_hat[AEMI_MLKEM_MAX_K],
    const uint8_t rho[32],
    const uint8_t r_coins[32],
    const mlkem_params_t *p,
    int backend
) {
    aemi_mlkem_poly_t at[AEMI_MLKEM_MAX_K][AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t r_vec[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t e1[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t e2;
    aemi_mlkem_poly_t u[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t v;
    aemi_mlkem_poly_t k_poly;

    gen_matrix(at, rho, p->k, 1, backend);
    sample_noise_vec(r_vec, r_coins, 0u, p->k, p->eta1, backend);
    sample_noise_vec(e1, r_coins, (uint8_t)p->k, p->k, 2u, backend);
    sample_noise_1x(&e2, r_coins, (uint8_t)(2u * p->k), 2u);

    for (size_t i = 0u; i < p->k; i++) {
        aemi_mlkem_ntt_resolved(r_vec[i].coeffs, backend);
    }

    for (size_t i = 0u; i < p->k; i++) {
        polyvec_basemul_acc(&u[i], at[i], r_vec, p->k, backend);
        aemi_mlkem_invntt_resolved(u[i].coeffs, backend);
        aemi_mlkem_poly_add(u[i].coeffs, u[i].coeffs, e1[i].coeffs);
        aemi_mlkem_poly_reduce(u[i].coeffs, backend);
    }

    polyvec_basemul_acc(&v, t_hat, r_vec, p->k, backend);
    aemi_mlkem_invntt_resolved(v.coeffs, backend);
    aemi_mlkem_poly_frommsg(k_poly.coeffs, m);
    aemi_mlkem_poly_add(v.coeffs, v.coeffs, e2.coeffs);
    aemi_mlkem_poly_add(v.coeffs, v.coeffs, k_poly.coeffs);
    aemi_mlkem_poly_reduce(v.coeffs, backend);

    const size_t u_poly_bytes = (p->du == 11u) ? 352u : 320u;
    for (size_t i = 0u; i < p->k; i++) {
        if (p->du == 11u) {
            aemi_mlkem_poly_compress_d11(ct + i * u_poly_bytes, u[i].coeffs);
        } else {
            aemi_mlkem_poly_compress_d10(ct + i * u_poly_bytes, u[i].coeffs);
        }
    }
    if (p->dv == 5u) {
        aemi_mlkem_poly_compress_d5(ct + p->k * u_poly_bytes, v.coeffs);
    } else {
        aemi_mlkem_poly_compress_d4(ct + p->k * u_poly_bytes, v.coeffs);
    }

    aemi_mlkem_wipe(r_vec, sizeof(r_vec));
    aemi_mlkem_wipe(e1, sizeof(e1));
    aemi_mlkem_wipe(&e2, sizeof(e2));
    aemi_mlkem_wipe(u, sizeof(u));
    aemi_mlkem_wipe(&v, sizeof(v));
    aemi_mlkem_wipe(&k_poly, sizeof(k_poly));
}

int aemi_mlkem_validate_ek(int variant, const uint8_t *ek, size_t ek_len) {
    mlkem_params_t p;
    if (!get_params(variant, &p)) {
        return AEMI_MLKEM_ERR_INVALID_VARIANT;
    }
    if (ek == NULL || ek_len != p.ek_bytes) {
        return AEMI_MLKEM_ERR_INVALID_BUFFER_SIZE;
    }
    aemi_mlkem_poly_t tmp;
    int all_ok = 1;
    for (size_t i = 0u; i < p.k; i++) {
        all_ok &= aemi_mlkem_poly_frombytes_checked(tmp.coeffs, ek + i * AEMI_MLKEM_POLYBYTES);
    }
    return all_ok ? AEMI_MLKEM_OK : AEMI_MLKEM_ERR_INVALID_EK;
}

int aemi_mlkem_keygen_derand(
    int variant,
    uint8_t *ek,
    size_t ek_len,
    uint8_t *dk,
    size_t dk_len,
    const uint8_t seed[64],
    int backend
) {
    mlkem_params_t p;
    if (!get_params(variant, &p)) {
        return AEMI_MLKEM_ERR_INVALID_VARIANT;
    }
    if (ek == NULL || dk == NULL || seed == NULL || ek_len != p.ek_bytes || dk_len != p.dk_bytes) {
        return AEMI_MLKEM_ERR_INVALID_BUFFER_SIZE;
    }

    const int resolved = aemi_mlkem_resolve(backend);
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();

    // FIPS 203 Alg. 13 line 1: (rho, sigma) = G(d || k).
    uint8_t g_in[33];
    uint8_t g_out[64];
    memcpy(g_in, seed, 32u);
    g_in[32] = (uint8_t)p.k;
    aemi_sha3_512(g_out, g_in, sizeof(g_in));
    const uint8_t *rho = g_out;
    const uint8_t *sigma = g_out + 32u;

    aemi_mlkem_poly_t a_mat[AEMI_MLKEM_MAX_K][AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t s_vec[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t e_vec[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t t_vec[AEMI_MLKEM_MAX_K];

    gen_matrix(a_mat, rho, p.k, 0, resolved);
    sample_noise_vec(s_vec, sigma, 0u, p.k, p.eta1, resolved);
    sample_noise_vec(e_vec, sigma, (uint8_t)p.k, p.k, p.eta1, resolved);

    for (size_t i = 0u; i < p.k; i++) {
        aemi_mlkem_ntt_resolved(s_vec[i].coeffs, resolved);
        aemi_mlkem_ntt_resolved(e_vec[i].coeffs, resolved);
        aemi_mlkem_poly_reduce(s_vec[i].coeffs, resolved);
    }

    for (size_t i = 0u; i < p.k; i++) {
        polyvec_basemul_acc(&t_vec[i], a_mat[i], s_vec, p.k, resolved);
        aemi_mlkem_poly_tomont(t_vec[i].coeffs, resolved);
        aemi_mlkem_poly_add(t_vec[i].coeffs, t_vec[i].coeffs, e_vec[i].coeffs);
        aemi_mlkem_poly_reduce(t_vec[i].coeffs, resolved);
    }

    // Encode ek = ByteEncode_12(t_hat) || rho
    const size_t pke_len = p.k * AEMI_MLKEM_POLYBYTES;
    for (size_t i = 0u; i < p.k; i++) {
        aemi_mlkem_poly_tobytes(ek + i * AEMI_MLKEM_POLYBYTES, t_vec[i].coeffs);
        aemi_mlkem_poly_tobytes(dk + i * AEMI_MLKEM_POLYBYTES, s_vec[i].coeffs);
    }
    memcpy(ek + pke_len, rho, 32u);

    // Encode dk = dk_PKE || ek || H(ek) || z (FIPS 203 Alg. 16)
    memcpy(dk + pke_len, ek, p.ek_bytes);
    aemi_sha3_256(dk + pke_len + p.ek_bytes, ek, p.ek_bytes);
    memcpy(dk + pke_len + p.ek_bytes + 32u, seed + 32u, 32u);

    aemi_mlkem_wipe(g_in, sizeof(g_in));
    aemi_mlkem_wipe(g_out, sizeof(g_out));
    aemi_mlkem_wipe(s_vec, sizeof(s_vec));
    aemi_mlkem_wipe(e_vec, sizeof(e_vec));
    aemi_mlkem_wipe(t_vec, sizeof(t_vec));

    aemi_cpu_timing_safe_end(token);
    return AEMI_MLKEM_OK;
}

int aemi_mlkem_encaps_derand(
    int variant,
    uint8_t *ct,
    size_t ct_len,
    uint8_t ss[32],
    const uint8_t *ek,
    size_t ek_len,
    const uint8_t m[32],
    int backend
) {
    mlkem_params_t p;
    if (!get_params(variant, &p)) {
        return AEMI_MLKEM_ERR_INVALID_VARIANT;
    }
    if (ct == NULL || ss == NULL || ek == NULL || m == NULL ||
        ct_len != p.ct_bytes || ek_len != p.ek_bytes) {
        return AEMI_MLKEM_ERR_INVALID_BUFFER_SIZE;
    }

    // FIPS 203 §7.2 encapsulation key modulus check before using ek.
    aemi_mlkem_poly_t t_hat[AEMI_MLKEM_MAX_K];
    int ek_valid = 1;
    for (size_t i = 0u; i < p.k; i++) {
        ek_valid &= aemi_mlkem_poly_frombytes_checked(t_hat[i].coeffs, ek + i * AEMI_MLKEM_POLYBYTES);
    }
    if (!ek_valid) {
        return AEMI_MLKEM_ERR_INVALID_EK;
    }

    const int resolved = aemi_mlkem_resolve(backend);
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();

    // (K, r) = G(m || H(ek))
    uint8_t buf[64];
    uint8_t kr[64];
    memcpy(buf, m, 32u);
    aemi_sha3_256(buf + 32u, ek, p.ek_bytes);
    aemi_sha3_512(kr, buf, sizeof(buf));

    const uint8_t *rho = ek + p.k * AEMI_MLKEM_POLYBYTES;
    kpke_encrypt(ct, m, t_hat, rho, kr + 32u, &p, resolved);
    memcpy(ss, kr, 32u);

    aemi_mlkem_wipe(buf, sizeof(buf));
    aemi_mlkem_wipe(kr, sizeof(kr));
    aemi_cpu_timing_safe_end(token);
    return AEMI_MLKEM_OK;
}

int aemi_mlkem_decaps(
    int variant,
    uint8_t ss[32],
    const uint8_t *ct,
    size_t ct_len,
    const uint8_t *dk,
    size_t dk_len,
    int backend
) {
    mlkem_params_t p;
    if (!get_params(variant, &p)) {
        return AEMI_MLKEM_ERR_INVALID_VARIANT;
    }
    if (ss == NULL || ct == NULL || dk == NULL || ct_len != p.ct_bytes || dk_len != p.dk_bytes) {
        return AEMI_MLKEM_ERR_INVALID_BUFFER_SIZE;
    }

    const size_t pke_len = p.k * AEMI_MLKEM_POLYBYTES;
    const uint8_t *ek = dk + pke_len;
    const uint8_t *h_stored = ek + p.ek_bytes;
    const uint8_t *z = h_stored + 32u;

    // FIPS 203 §7.3 decapsulation key hash check: H(ek) == dk[768*k+32 ..< 768*k+64].
    uint8_t h_computed[32];
    aemi_sha3_256(h_computed, ek, p.ek_bytes);
    if (!aemi_mlkem_equal(h_computed, h_stored, 32u)) {
        aemi_mlkem_wipe(h_computed, sizeof(h_computed));
        return AEMI_MLKEM_ERR_INVALID_DK;
    }

    aemi_mlkem_poly_t s_hat[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t t_hat[AEMI_MLKEM_MAX_K];
    int keys_valid = 1;
    for (size_t i = 0u; i < p.k; i++) {
        keys_valid &= aemi_mlkem_poly_frombytes_checked(s_hat[i].coeffs, dk + i * AEMI_MLKEM_POLYBYTES);
        keys_valid &= aemi_mlkem_poly_frombytes_checked(t_hat[i].coeffs, ek + i * AEMI_MLKEM_POLYBYTES);
    }
    if (!keys_valid) {
        aemi_mlkem_wipe(s_hat, sizeof(s_hat));
        aemi_mlkem_wipe(h_computed, sizeof(h_computed));
        return AEMI_MLKEM_ERR_INVALID_DK;
    }

    const int resolved = aemi_mlkem_resolve(backend);
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();

    // K-PKE.Decrypt(dk_PKE, ct) -> m'
    aemi_mlkem_poly_t u[AEMI_MLKEM_MAX_K];
    aemi_mlkem_poly_t v;
    aemi_mlkem_poly_t mp;
    const size_t u_poly_bytes = (p.du == 11u) ? 352u : 320u;
    for (size_t i = 0u; i < p.k; i++) {
        if (p.du == 11u) {
            aemi_mlkem_poly_decompress_d11(u[i].coeffs, ct + i * u_poly_bytes);
        } else {
            aemi_mlkem_poly_decompress_d10(u[i].coeffs, ct + i * u_poly_bytes);
        }
        aemi_mlkem_ntt_resolved(u[i].coeffs, resolved);
    }
    if (p.dv == 5u) {
        aemi_mlkem_poly_decompress_d5(v.coeffs, ct + p.k * u_poly_bytes);
    } else {
        aemi_mlkem_poly_decompress_d4(v.coeffs, ct + p.k * u_poly_bytes);
    }

    polyvec_basemul_acc(&mp, s_hat, u, p.k, resolved);
    aemi_mlkem_invntt_resolved(mp.coeffs, resolved);
    aemi_mlkem_poly_sub(mp.coeffs, v.coeffs, mp.coeffs);
    aemi_mlkem_poly_reduce(mp.coeffs, resolved);

    uint8_t buf[64];
    uint8_t kr[64];
    aemi_mlkem_poly_tomsg(buf, mp.coeffs);
    memcpy(buf + 32u, h_stored, 32u);
    aemi_sha3_512(kr, buf, sizeof(buf));

    // Re-encrypt and compare in constant time.
    uint8_t cmp_ct[AEMI_MLKEM1024_CT_BYTES];
    const uint8_t *rho = ek + pke_len;
    kpke_encrypt(cmp_ct, buf, t_hat, rho, kr + 32u, &p, resolved);
    const uint8_t mismatch = (uint8_t)(1 - aemi_mlkem_equal(ct, cmp_ct, p.ct_bytes));

    // Implicit rejection key: K_bar = J(z || c) = SHAKE256(z || c, 32).
    uint8_t reject_in[32u + AEMI_MLKEM1024_CT_BYTES];
    uint8_t k_bar[32];
    memcpy(reject_in, z, 32u);
    memcpy(reject_in + 32u, ct, p.ct_bytes);
    aemi_shake256(k_bar, 32u, reject_in, 32u + p.ct_bytes);

    // Constant-time select: ss = mismatch ? k_bar : kr[0..<32].
    memcpy(ss, kr, 32u);
    aemi_mlkem_cmov(ss, k_bar, 32u, mismatch);

    aemi_mlkem_wipe(h_computed, sizeof(h_computed));
    aemi_mlkem_wipe(s_hat, sizeof(s_hat));
    aemi_mlkem_wipe(u, sizeof(u));
    aemi_mlkem_wipe(&v, sizeof(v));
    aemi_mlkem_wipe(&mp, sizeof(mp));
    aemi_mlkem_wipe(buf, sizeof(buf));
    aemi_mlkem_wipe(kr, sizeof(kr));
    aemi_mlkem_wipe(cmp_ct, sizeof(cmp_ct));
    aemi_mlkem_wipe(reject_in, sizeof(reject_in));
    aemi_mlkem_wipe(k_bar, sizeof(k_bar));

    aemi_cpu_timing_safe_end(token);
    return AEMI_MLKEM_OK;
}
