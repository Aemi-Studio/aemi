//
//  aemi_chacha_scalar.c
//  CAemiAEAD
//
//  Constant-time RFC 8439 ChaCha20 and radix-2^26 Poly1305 (Donna-style 5-limb arithmetic).
//

#include "aemi_aead_internal.h"

#include <CAemiCPU.h>
#include <string.h>

static inline uint32_t rotl32(uint32_t x, unsigned int n) {
    return (x << n) | (x >> (32u - n));
}

#define QR(a, b, c, d)            \
    do {                          \
        a += b; d ^= a; d = rotl32(d, 16u); \
        c += d; b ^= c; b = rotl32(b, 12u); \
        a += b; d ^= a; d = rotl32(d, 8u);  \
        c += d; b ^= c; b = rotl32(b, 7u);  \
    } while (0)

void aemi_chacha20_block(uint8_t out[64], const uint8_t key[32], uint32_t counter, const uint8_t nonce[12]) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint32_t s[16];
    s[0] = 0x61707865u; s[1] = 0x3320646eu; s[2] = 0x79622d32u; s[3] = 0x6b206574u;
    for (size_t i = 0u; i < 8u; i++) {
        s[4u + i] = aead_load32_le(key + 4u * i);
    }
    s[12] = counter;
    s[13] = aead_load32_le(nonce + 0u);
    s[14] = aead_load32_le(nonce + 4u);
    s[15] = aead_load32_le(nonce + 8u);

    uint32_t x[16];
    memcpy(x, s, sizeof(x));
    for (int r = 0; r < 10; r++) {
        QR(x[0], x[4], x[8], x[12]);
        QR(x[1], x[5], x[9], x[13]);
        QR(x[2], x[6], x[10], x[14]);
        QR(x[3], x[7], x[11], x[15]);
        QR(x[0], x[5], x[10], x[15]);
        QR(x[1], x[6], x[11], x[12]);
        QR(x[2], x[7], x[8], x[13]);
        QR(x[3], x[4], x[9], x[14]);
    }
    for (size_t i = 0u; i < 16u; i++) {
        aead_store32_le(out + 4u * i, x[i] + s[i]);
    }
    aemi_aead_wipe(s, sizeof(s));
    aemi_aead_wipe(x, sizeof(x));
    aemi_cpu_timing_safe_end(token);
}

void aemi_chacha20_xor_scalar(
    const uint8_t key[32], const uint8_t nonce[12], uint32_t counter,
    const uint8_t *in, uint8_t *out, size_t len
) {
    uint8_t block[64];
    while (len > 0u) {
        aemi_chacha20_block(block, key, counter, nonce);
        counter++;
        const size_t take = len < 64u ? len : 64u;
        for (size_t i = 0u; i < take; i++) {
            out[i] = (uint8_t)(in[i] ^ block[i]);
        }
        in += take;
        out += take;
        len -= take;
    }
    aemi_aead_wipe(block, sizeof(block));
}

typedef struct {
    uint32_t r[5];
    uint32_t h[5];
    uint32_t pad[4];
} poly1305_state_t;

static void poly1305_init(poly1305_state_t *st, const uint8_t key[32]) {
    st->r[0] = (aead_load32_le(key + 0u)) & 0x3ffffffu;
    st->r[1] = (aead_load32_le(key + 3u) >> 2u) & 0x3ffff03u;
    st->r[2] = (aead_load32_le(key + 6u) >> 4u) & 0x3ffc0ffu;
    st->r[3] = (aead_load32_le(key + 9u) >> 6u) & 0x3f03fffu;
    st->r[4] = (aead_load32_le(key + 12u) >> 8u) & 0x00fffffu;

    st->h[0] = 0u; st->h[1] = 0u; st->h[2] = 0u; st->h[3] = 0u; st->h[4] = 0u;

    st->pad[0] = aead_load32_le(key + 16u);
    st->pad[1] = aead_load32_le(key + 20u);
    st->pad[2] = aead_load32_le(key + 24u);
    st->pad[3] = aead_load32_le(key + 28u);
}

static void poly1305_blocks(poly1305_state_t *st, const uint8_t *m, size_t bytes, uint32_t hibit) {
    const uint32_t r0 = st->r[0], r1 = st->r[1], r2 = st->r[2], r3 = st->r[3], r4 = st->r[4];
    const uint32_t s1 = r1 * 5u, s2 = r2 * 5u, s3 = r3 * 5u, s4 = r4 * 5u;
    uint32_t h0 = st->h[0], h1 = st->h[1], h2 = st->h[2], h3 = st->h[3], h4 = st->h[4];

    while (bytes >= 16u) {
        h0 += (aead_load32_le(m + 0u)) & 0x3ffffffu;
        h1 += (aead_load32_le(m + 3u) >> 2u) & 0x3ffffffu;
        h2 += (aead_load32_le(m + 6u) >> 4u) & 0x3ffffffu;
        h3 += (aead_load32_le(m + 9u) >> 6u) & 0x3ffffffu;
        h4 += (aead_load32_le(m + 12u) >> 8u) | hibit;

        const uint64_t d0 = (uint64_t)h0 * r0 + (uint64_t)h1 * s4 + (uint64_t)h2 * s3 + (uint64_t)h3 * s2 + (uint64_t)h4 * s1;
        uint64_t d1 = (uint64_t)h0 * r1 + (uint64_t)h1 * r0 + (uint64_t)h2 * s4 + (uint64_t)h3 * s3 + (uint64_t)h4 * s2;
        uint64_t d2 = (uint64_t)h0 * r2 + (uint64_t)h1 * r1 + (uint64_t)h2 * r0 + (uint64_t)h3 * s4 + (uint64_t)h4 * s3;
        uint64_t d3 = (uint64_t)h0 * r3 + (uint64_t)h1 * r2 + (uint64_t)h2 * r1 + (uint64_t)h3 * r0 + (uint64_t)h4 * s4;
        uint64_t d4 = (uint64_t)h0 * r4 + (uint64_t)h1 * r3 + (uint64_t)h2 * r2 + (uint64_t)h3 * r1 + (uint64_t)h4 * r0;

        uint32_t c = (uint32_t)(d0 >> 26u); h0 = (uint32_t)d0 & 0x3ffffffu;
        d1 += c; c = (uint32_t)(d1 >> 26u); h1 = (uint32_t)d1 & 0x3ffffffu;
        d2 += c; c = (uint32_t)(d2 >> 26u); h2 = (uint32_t)d2 & 0x3ffffffu;
        d3 += c; c = (uint32_t)(d3 >> 26u); h3 = (uint32_t)d3 & 0x3ffffffu;
        d4 += c; c = (uint32_t)(d4 >> 26u); h4 = (uint32_t)d4 & 0x3ffffffu;
        h0 += c * 5u; c = h0 >> 26u; h0 &= 0x3ffffffu;
        h1 += c;

        m += 16u;
        bytes -= 16u;
    }

    st->h[0] = h0; st->h[1] = h1; st->h[2] = h2; st->h[3] = h3; st->h[4] = h4;
}

static void poly1305_update_padded(poly1305_state_t *st, const uint8_t *data, size_t len) {
    const size_t full = len & ~(size_t)15u;
    if (full > 0u) {
        poly1305_blocks(st, data, full, 1u << 24u);
    }
    const size_t rem = len - full;
    if (rem > 0u) {
        uint8_t tail[16];
        memset(tail, 0, sizeof(tail));
        memcpy(tail, data + full, rem);
        poly1305_blocks(st, tail, 16u, 1u << 24u);
        aemi_aead_wipe(tail, sizeof(tail));
    }
}

static void poly1305_finish(poly1305_state_t *st, uint8_t mac[16]) {
    uint32_t h0 = st->h[0], h1 = st->h[1], h2 = st->h[2], h3 = st->h[3], h4 = st->h[4];
    uint32_t c = h1 >> 26u; h1 &= 0x3ffffffu;
    h2 += c; c = h2 >> 26u; h2 &= 0x3ffffffu;
    h3 += c; c = h3 >> 26u; h3 &= 0x3ffffffu;
    h4 += c; c = h4 >> 26u; h4 &= 0x3ffffffu;
    h0 += c * 5u; c = h0 >> 26u; h0 &= 0x3ffffffu;
    h1 += c;

    uint32_t g0 = h0 + 5u; c = g0 >> 26u; g0 &= 0x3ffffffu;
    uint32_t g1 = h1 + c;  c = g1 >> 26u; g1 &= 0x3ffffffu;
    uint32_t g2 = h2 + c;  c = g2 >> 26u; g2 &= 0x3ffffffu;
    uint32_t g3 = h3 + c;  c = g3 >> 26u; g3 &= 0x3ffffffu;
    uint32_t g4 = h4 + c - (1u << 26u);

    uint32_t mask = (g4 >> 31u) - 1u;
    g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask;
    mask = ~mask;
    h0 = (h0 & mask) | g0;
    h1 = (h1 & mask) | g1;
    h2 = (h2 & mask) | g2;
    h3 = (h3 & mask) | g3;
    h4 = (h4 & mask) | g4;

    uint64_t f = (uint64_t)((h0 | (h1 << 26u))) + st->pad[0];
    aead_store32_le(mac + 0u, (uint32_t)f);
    f = (uint64_t)(((h1 >> 6u) | (h2 << 20u))) + st->pad[1] + (f >> 32u);
    aead_store32_le(mac + 4u, (uint32_t)f);
    f = (uint64_t)(((h2 >> 12u) | (h3 << 14u))) + st->pad[2] + (f >> 32u);
    aead_store32_le(mac + 8u, (uint32_t)f);
    f = (uint64_t)(((h3 >> 18u) | (h4 << 8u))) + st->pad[3] + (f >> 32u);
    aead_store32_le(mac + 12u, (uint32_t)f);
}

void aemi_poly1305_mac_aead(
    uint8_t tag[16],
    const uint8_t otk[32],
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ciphertext,
    size_t ct_len
) {
    poly1305_state_t st;
    poly1305_init(&st, otk);
    if (aad_len > 0u) {
        poly1305_update_padded(&st, aad, aad_len);
    }
    if (ct_len > 0u) {
        poly1305_update_padded(&st, ciphertext, ct_len);
    }
    uint8_t lens[16];
    aead_store64_le(lens + 0u, (uint64_t)aad_len);
    aead_store64_le(lens + 8u, (uint64_t)ct_len);
    poly1305_blocks(&st, lens, 16u, 1u << 24u);
    poly1305_finish(&st, tag);
    aemi_aead_wipe(&st, sizeof(st));
}
