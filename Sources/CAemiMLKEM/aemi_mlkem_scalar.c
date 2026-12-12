//
//  aemi_mlkem_scalar.c
//  CAemiMLKEM
//
//  Constant-time C11 scalar reference for FIPS 203 ML-KEM polynomial arithmetic, NTT, compression,
//  CBD noise sampling, and rejection sampling.
//

#include "aemi_mlkem_internal.h"

const int16_t aemi_mlkem_zetas[128] = {
    -1044,  -758,  -359, -1517,  1493,  1422,   287,   202,
     -171,   622,  1577,   182,   962, -1202, -1474,  1468,
      573, -1325,   264,   383,  -829,  1458, -1602,  -130,
     -681,  1017,   732,   608, -1542,   411,  -205, -1571,
     1223,   652,  -552,  1015, -1293,  1491,  -282, -1544,
      516,    -8,  -320,  -666, -1618, -1162,   126,  1469,
     -853,   -90,  -271,   830,   107, -1421,  -247,  -951,
     -398,   961, -1508,  -725,   448, -1065,   677, -1275,
    -1103,   430,   555,   843, -1251,   871,  1550,   105,
      422,   587,   177,  -235,  -291,  -460,  1574,  1653,
     -246,   778,  1159,  -147,  -777,  1483,  -602,  1119,
    -1590,   644,  -872,   349,   418,   329,  -156,   -75,
      817,  1097,   603,   610,  1322, -1285, -1465,   384,
    -1215,  -136,  1218, -1335,  -874,   220, -1187, -1659,
    -1185, -1530, -1278,   794, -1510,  -854,  -870,   478,
     -108,  -308,   996,   991,   958, -1460,  1522,  1628
};

int16_t aemi_mlkem_mont_reduce(int32_t a) {
    int16_t t = (int16_t)((int16_t)a * (int16_t)AEMI_MLKEM_QINV);
    return (int16_t)((a - (int32_t)t * AEMI_MLKEM_Q) >> 16);
}

int16_t aemi_mlkem_barrett_reduce(int16_t a) {
    const int32_t v = 20159;  // round(2^26 / 3329)
    int16_t t = (int16_t)(((int32_t)v * (int32_t)a + (1 << 25)) >> 26);
    return (int16_t)(a - (int16_t)(t * (int16_t)AEMI_MLKEM_Q));
}

static inline int16_t fqmul(int16_t a, int16_t b) {
    return aemi_mlkem_mont_reduce((int32_t)a * (int32_t)b);
}

/// Constant-time canonical reduction to [0, q - 1].
static inline uint16_t csubq_canon(int16_t a) {
    int16_t r = aemi_mlkem_barrett_reduce(a);
    r = (int16_t)(r + ((r >> 15) & AEMI_MLKEM_Q));
    return (uint16_t)r;
}

void aemi_mlkem_ntt_scalar(int16_t r[256]) {
    size_t k = 1u;
    for (size_t len = 128u; len >= 2u; len >>= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16_t zeta = aemi_mlkem_zetas[k++];
            for (size_t j = start; j < start + len; j++) {
                const int16_t t = fqmul(zeta, r[j + len]);
                r[j + len] = (int16_t)(r[j] - t);
                r[j] = (int16_t)(r[j] + t);
            }
        }
    }
}

void aemi_mlkem_invntt_scalar(int16_t r[256]) {
    size_t k = 127u;
    for (size_t len = 2u; len <= 128u; len <<= 1u) {
        for (size_t start = 0u; start < 256u; start += 2u * len) {
            const int16_t zeta = aemi_mlkem_zetas[k--];
            for (size_t j = start; j < start + len; j++) {
                const int16_t t = r[j];
                r[j] = aemi_mlkem_barrett_reduce((int16_t)(t + r[j + len]));
                r[j + len] = (int16_t)(r[j + len] - t);
                r[j + len] = fqmul(zeta, r[j + len]);
            }
        }
    }
    for (size_t j = 0u; j < 256u; j++) {
        r[j] = fqmul(r[j], (int16_t)AEMI_MLKEM_INVNTT_F);
    }
}

static inline void basemul_pair(int16_t r[2], const int16_t a[2], const int16_t b[2], int16_t zeta) {
    r[0] = (int16_t)(fqmul(fqmul(a[1], b[1]), zeta) + fqmul(a[0], b[0]));
    r[1] = (int16_t)(fqmul(a[0], b[1]) + fqmul(a[1], b[0]));
}

void aemi_mlkem_basemul_acc_scalar(int16_t out[256], const int16_t a[256], const int16_t b[256], int accumulate) {
    for (size_t i = 0u; i < 64u; i++) {
        int16_t p0[2];
        int16_t p1[2];
        const int16_t zeta = aemi_mlkem_zetas[64u + i];
        basemul_pair(p0, &a[4u * i], &b[4u * i], zeta);
        basemul_pair(p1, &a[4u * i + 2u], &b[4u * i + 2u], (int16_t)(-zeta));
        if (accumulate) {
            out[4u * i + 0u] = (int16_t)(out[4u * i + 0u] + p0[0]);
            out[4u * i + 1u] = (int16_t)(out[4u * i + 1u] + p0[1]);
            out[4u * i + 2u] = (int16_t)(out[4u * i + 2u] + p1[0]);
            out[4u * i + 3u] = (int16_t)(out[4u * i + 3u] + p1[1]);
        } else {
            out[4u * i + 0u] = p0[0];
            out[4u * i + 1u] = p0[1];
            out[4u * i + 2u] = p1[0];
            out[4u * i + 3u] = p1[1];
        }
    }
}

void aemi_mlkem_poly_reduce_scalar(int16_t r[256]) {
    for (size_t i = 0u; i < 256u; i++) {
        r[i] = aemi_mlkem_barrett_reduce(r[i]);
    }
}

void aemi_mlkem_poly_tomont_scalar(int16_t r[256]) {
    for (size_t i = 0u; i < 256u; i++) {
        r[i] = fqmul(r[i], (int16_t)AEMI_MLKEM_MONT_R2);
    }
}

void aemi_mlkem_poly_add(int16_t out[256], const int16_t a[256], const int16_t b[256]) {
    for (size_t i = 0u; i < 256u; i++) {
        out[i] = (int16_t)(a[i] + b[i]);
    }
}

void aemi_mlkem_poly_sub(int16_t out[256], const int16_t a[256], const int16_t b[256]) {
    for (size_t i = 0u; i < 256u; i++) {
        out[i] = (int16_t)(a[i] - b[i]);
    }
}

void aemi_mlkem_poly_tobytes(uint8_t r[384], const int16_t a[256]) {
    for (size_t i = 0u; i < 128u; i++) {
        const uint16_t t0 = csubq_canon(a[2u * i]);
        const uint16_t t1 = csubq_canon(a[2u * i + 1u]);
        r[3u * i + 0u] = (uint8_t)(t0);
        r[3u * i + 1u] = (uint8_t)((t0 >> 8u) | (t1 << 4u));
        r[3u * i + 2u] = (uint8_t)(t1 >> 4u);
    }
}

/// Decodes 384 bytes into 256 12-bit coefficients and validates every coefficient < 3329 (FIPS 203 §7.2).
/// Returns 1 if all coefficients are canonical, 0 otherwise (without early exit on failure).
int aemi_mlkem_poly_frombytes_checked(int16_t r[256], const uint8_t a[384]) {
    uint32_t bad = 0u;
    for (size_t i = 0u; i < 128u; i++) {
        const uint16_t d0 = (uint16_t)((uint16_t)a[3u * i + 0u] | (((uint16_t)a[3u * i + 1u] & 0x0fu) << 8u));
        const uint16_t d1 = (uint16_t)(((uint16_t)a[3u * i + 1u] >> 4u) | ((uint16_t)a[3u * i + 2u] << 4u));
        r[2u * i + 0u] = (int16_t)d0;
        r[2u * i + 1u] = (int16_t)d1;
        bad |= (uint32_t)(d0 >= (uint16_t)AEMI_MLKEM_Q);
        bad |= (uint32_t)(d1 >= (uint16_t)AEMI_MLKEM_Q);
    }
    return bad == 0u ? 1 : 0;
}

void aemi_mlkem_poly_frommsg(int16_t r[256], const uint8_t msg[32]) {
    for (size_t i = 0u; i < 32u; i++) {
        for (size_t j = 0u; j < 8u; j++) {
            const int16_t mask = (int16_t)(-((int16_t)((msg[i] >> j) & 1u)));
            r[8u * i + j] = (int16_t)(mask & (int16_t)((AEMI_MLKEM_Q + 1) / 2));
        }
    }
}

/// Division-free constant-time Compress_1(x) = round(2x / q) mod 2.
void aemi_mlkem_poly_tomsg(uint8_t msg[32], const int16_t a[256]) {
    for (size_t i = 0u; i < 32u; i++) {
        uint8_t byte = 0u;
        for (size_t j = 0u; j < 8u; j++) {
            const uint32_t x = csubq_canon(a[8u * i + j]);
            const uint32_t bit = ((((x << 1u) + 1664u) * 5040u) >> 24u) & 1u;
            byte |= (uint8_t)(bit << j);
        }
        msg[i] = byte;
    }
}

/// Division-free constant-time Compress_4(x) = round(16x / q) mod 16.
void aemi_mlkem_poly_compress_d4(uint8_t r[128], const int16_t a[256]) {
    for (size_t i = 0u; i < 128u; i++) {
        const uint32_t x0 = csubq_canon(a[2u * i + 0u]);
        const uint32_t x1 = csubq_canon(a[2u * i + 1u]);
        const uint32_t t0 = ((((x0 << 4u) + 1664u) * 5040u) >> 24u) & 0x0fu;
        const uint32_t t1 = ((((x1 << 4u) + 1664u) * 5040u) >> 24u) & 0x0fu;
        r[i] = (uint8_t)(t0 | (t1 << 4u));
    }
}

void aemi_mlkem_poly_decompress_d4(int16_t r[256], const uint8_t a[128]) {
    for (size_t i = 0u; i < 128u; i++) {
        r[2u * i + 0u] = (int16_t)(((uint32_t)(a[i] & 0x0fu) * (uint32_t)AEMI_MLKEM_Q + 8u) >> 4u);
        r[2u * i + 1u] = (int16_t)(((uint32_t)(a[i] >> 4u) * (uint32_t)AEMI_MLKEM_Q + 8u) >> 4u);
    }
}

/// Division-free constant-time Compress_5(x) = round(32x / q) mod 32.
void aemi_mlkem_poly_compress_d5(uint8_t r[160], const int16_t a[256]) {
    for (size_t i = 0u; i < 32u; i++) {
        uint32_t t[8];
        for (size_t j = 0u; j < 8u; j++) {
            const uint32_t x = csubq_canon(a[8u * i + j]);
            t[j] = ((((x << 5u) + 1664u) * 5040u) >> 24u) & 0x1fu;
        }
        r[5u * i + 0u] = (uint8_t)((t[0] >> 0u) | (t[1] << 5u));
        r[5u * i + 1u] = (uint8_t)((t[1] >> 3u) | (t[2] << 2u) | (t[3] << 7u));
        r[5u * i + 2u] = (uint8_t)((t[3] >> 1u) | (t[4] << 4u));
        r[5u * i + 3u] = (uint8_t)((t[4] >> 4u) | (t[5] << 1u) | (t[6] << 6u));
        r[5u * i + 4u] = (uint8_t)((t[6] >> 2u) | (t[7] << 3u));
    }
}

void aemi_mlkem_poly_decompress_d5(int16_t r[256], const uint8_t a[160]) {
    for (size_t i = 0u; i < 32u; i++) {
        uint32_t t[8];
        t[0] = (uint32_t)(a[5u * i + 0u] & 0x1fu);
        t[1] = (uint32_t)(((a[5u * i + 0u] >> 5u) | ((uint32_t)a[5u * i + 1u] << 3u)) & 0x1fu);
        t[2] = (uint32_t)((a[5u * i + 1u] >> 2u) & 0x1fu);
        t[3] = (uint32_t)(((a[5u * i + 1u] >> 7u) | ((uint32_t)a[5u * i + 2u] << 1u)) & 0x1fu);
        t[4] = (uint32_t)(((a[5u * i + 2u] >> 4u) | ((uint32_t)a[5u * i + 3u] << 4u)) & 0x1fu);
        t[5] = (uint32_t)((a[5u * i + 3u] >> 1u) & 0x1fu);
        t[6] = (uint32_t)(((a[5u * i + 3u] >> 6u) | ((uint32_t)a[5u * i + 4u] << 2u)) & 0x1fu);
        t[7] = (uint32_t)(a[5u * i + 4u] >> 3u);
        for (size_t j = 0u; j < 8u; j++) {
            r[8u * i + j] = (int16_t)((t[j] * (uint32_t)AEMI_MLKEM_Q + 16u) >> 5u);
        }
    }
}

/// Division-free constant-time Compress_10(x) = round(1024x / q) mod 1024.
void aemi_mlkem_poly_compress_d10(uint8_t r[320], const int16_t a[256]) {
    for (size_t i = 0u; i < 64u; i++) {
        uint32_t t[4];
        for (size_t j = 0u; j < 4u; j++) {
            const uint64_t x = csubq_canon(a[4u * i + j]);
            t[j] = (uint32_t)(((((x << 10u) + 1664ULL) * 161271ULL) >> 29u) & 0x3ffULL);
        }
        r[5u * i + 0u] = (uint8_t)(t[0] >> 0u);
        r[5u * i + 1u] = (uint8_t)((t[0] >> 8u) | (t[1] << 2u));
        r[5u * i + 2u] = (uint8_t)((t[1] >> 6u) | (t[2] << 4u));
        r[5u * i + 3u] = (uint8_t)((t[2] >> 4u) | (t[3] << 6u));
        r[5u * i + 4u] = (uint8_t)(t[3] >> 2u);
    }
}

void aemi_mlkem_poly_decompress_d10(int16_t r[256], const uint8_t a[320]) {
    for (size_t i = 0u; i < 64u; i++) {
        uint32_t t[4];
        t[0] = ((uint32_t)a[5u * i + 0u] | ((uint32_t)a[5u * i + 1u] << 8u)) & 0x3ffu;
        t[1] = (((uint32_t)a[5u * i + 1u] >> 2u) | ((uint32_t)a[5u * i + 2u] << 6u)) & 0x3ffu;
        t[2] = (((uint32_t)a[5u * i + 2u] >> 4u) | ((uint32_t)a[5u * i + 3u] << 4u)) & 0x3ffu;
        t[3] = (((uint32_t)a[5u * i + 3u] >> 6u) | ((uint32_t)a[5u * i + 4u] << 2u)) & 0x3ffu;
        for (size_t j = 0u; j < 4u; j++) {
            r[4u * i + j] = (int16_t)((t[j] * (uint32_t)AEMI_MLKEM_Q + 512u) >> 10u);
        }
    }
}

/// Division-free constant-time Compress_11(x) = round(2048x / q) mod 2048.
void aemi_mlkem_poly_compress_d11(uint8_t r[352], const int16_t a[256]) {
    for (size_t i = 0u; i < 32u; i++) {
        uint32_t t[8];
        for (size_t j = 0u; j < 8u; j++) {
            const uint64_t x = csubq_canon(a[8u * i + j]);
            t[j] = (uint32_t)(((((x << 11u) + 1664ULL) * 161271ULL) >> 29u) & 0x7ffULL);
        }
        r[11u * i + 0u] = (uint8_t)(t[0] >> 0u);
        r[11u * i + 1u] = (uint8_t)((t[0] >> 8u) | (t[1] << 3u));
        r[11u * i + 2u] = (uint8_t)((t[1] >> 5u) | (t[2] << 6u));
        r[11u * i + 3u] = (uint8_t)(t[2] >> 2u);
        r[11u * i + 4u] = (uint8_t)((t[2] >> 10u) | (t[3] << 1u));
        r[11u * i + 5u] = (uint8_t)((t[3] >> 7u) | (t[4] << 4u));
        r[11u * i + 6u] = (uint8_t)((t[4] >> 4u) | (t[5] << 7u));
        r[11u * i + 7u] = (uint8_t)(t[5] >> 1u);
        r[11u * i + 8u] = (uint8_t)((t[5] >> 9u) | (t[6] << 2u));
        r[11u * i + 9u] = (uint8_t)((t[6] >> 6u) | (t[7] << 5u));
        r[11u * i + 10u] = (uint8_t)(t[7] >> 3u);
    }
}

void aemi_mlkem_poly_decompress_d11(int16_t r[256], const uint8_t a[352]) {
    for (size_t i = 0u; i < 32u; i++) {
        uint32_t t[8];
        const uint8_t *p = &a[11u * i];
        t[0] = ((uint32_t)p[0] | ((uint32_t)p[1] << 8u)) & 0x7ffu;
        t[1] = (((uint32_t)p[1] >> 3u) | ((uint32_t)p[2] << 5u)) & 0x7ffu;
        t[2] = (((uint32_t)p[2] >> 6u) | ((uint32_t)p[3] << 2u) | ((uint32_t)p[4] << 10u)) & 0x7ffu;
        t[3] = (((uint32_t)p[4] >> 1u) | ((uint32_t)p[5] << 7u)) & 0x7ffu;
        t[4] = (((uint32_t)p[5] >> 4u) | ((uint32_t)p[6] << 4u)) & 0x7ffu;
        t[5] = (((uint32_t)p[6] >> 7u) | ((uint32_t)p[7] << 1u) | ((uint32_t)p[8] << 9u)) & 0x7ffu;
        t[6] = (((uint32_t)p[8] >> 2u) | ((uint32_t)p[9] << 6u)) & 0x7ffu;
        t[7] = (((uint32_t)p[9] >> 5u) | ((uint32_t)p[10] << 3u)) & 0x7ffu;
        for (size_t j = 0u; j < 8u; j++) {
            r[8u * i + j] = (int16_t)((t[j] * (uint32_t)AEMI_MLKEM_Q + 1024u) >> 11u);
        }
    }
}

static inline uint32_t load32_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8u) | ((uint32_t)p[2] << 16u) | ((uint32_t)p[3] << 24u);
}

static inline uint32_t load24_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8u) | ((uint32_t)p[2] << 16u);
}

void aemi_mlkem_cbd2(int16_t r[256], const uint8_t buf[128]) {
    for (size_t i = 0u; i < 32u; i++) {
        const uint32_t t = load32_le(buf + 4u * i);
        const uint32_t d = (t & 0x55555555u) + ((t >> 1u) & 0x55555555u);
        for (size_t j = 0u; j < 8u; j++) {
            const int16_t a = (int16_t)((d >> (4u * j)) & 0x3u);
            const int16_t b = (int16_t)((d >> (4u * j + 2u)) & 0x3u);
            r[8u * i + j] = (int16_t)(a - b);
        }
    }
}

void aemi_mlkem_cbd3(int16_t r[256], const uint8_t buf[192]) {
    for (size_t i = 0u; i < 64u; i++) {
        const uint32_t t = load24_le(buf + 3u * i);
        const uint32_t d = (t & 0x00249249u) + ((t >> 1u) & 0x00249249u) + ((t >> 2u) & 0x00249249u);
        for (size_t j = 0u; j < 4u; j++) {
            const int16_t a = (int16_t)((d >> (6u * j)) & 0x7u);
            const int16_t b = (int16_t)((d >> (6u * j + 3u)) & 0x7u);
            r[4u * i + j] = (int16_t)(a - b);
        }
    }
}

size_t aemi_mlkem_rej_uniform(int16_t *r, size_t len, const uint8_t *buf, size_t buflen) {
    size_t ctr = 0u;
    size_t pos = 0u;
    while (ctr < len && pos + 3u <= buflen) {
        const uint16_t d1 = (uint16_t)((uint16_t)buf[pos] | (((uint16_t)buf[pos + 1u] & 0x0fu) << 8u));
        const uint16_t d2 = (uint16_t)(((uint16_t)buf[pos + 1u] >> 4u) | ((uint16_t)buf[pos + 2u] << 4u));
        pos += 3u;
        if (d1 < (uint16_t)AEMI_MLKEM_Q) {
            r[ctr++] = (int16_t)d1;
        }
        if (ctr < len && d2 < (uint16_t)AEMI_MLKEM_Q) {
            r[ctr++] = (int16_t)d2;
        }
    }
    return ctr;
}
