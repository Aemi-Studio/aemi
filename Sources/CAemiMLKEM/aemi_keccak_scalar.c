//
//  aemi_keccak_scalar.c
//  CAemiMLKEM
//
//  Portable C11 FIPS 202 Keccak-f[1600], SHA3-256, SHA3-512, SHAKE128, and SHAKE256.
//

#include "aemi_mlkem_internal.h"

#include <CAemiCPU.h>
#include <string.h>

static const uint64_t keccak_rc[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL, 0x800000000000808aULL, 0x8000000080008000ULL,
    0x000000000000808bULL, 0x0000000080000001ULL, 0x8000000080008081ULL, 0x8000000000008009ULL,
    0x000000000000008aULL, 0x0000000000000088ULL, 0x0000000080008009ULL, 0x000000008000000aULL,
    0x000000008000808bULL, 0x800000000000008bULL, 0x8000000000008089ULL, 0x8000000000008003ULL,
    0x8000000000008002ULL, 0x8000000000000080ULL, 0x000000000000800aULL, 0x800000008000000aULL,
    0x8000000080008081ULL, 0x8000000000008080ULL, 0x0000000080000001ULL, 0x8000000080008008ULL
};

static inline uint64_t rol64(uint64_t x, unsigned int s) {
    return (x << s) | (x >> (64u - s));
}

static inline uint64_t load64_le(const uint8_t *p) {
    return ((uint64_t)p[0]) | ((uint64_t)p[1] << 8u) | ((uint64_t)p[2] << 16u) | ((uint64_t)p[3] << 24u) |
           ((uint64_t)p[4] << 32u) | ((uint64_t)p[5] << 40u) | ((uint64_t)p[6] << 48u) | ((uint64_t)p[7] << 56u);
}

static inline void store64_le(uint8_t *p, uint64_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8u);
    p[2] = (uint8_t)(v >> 16u);
    p[3] = (uint8_t)(v >> 24u);
    p[4] = (uint8_t)(v >> 32u);
    p[5] = (uint8_t)(v >> 40u);
    p[6] = (uint8_t)(v >> 48u);
    p[7] = (uint8_t)(v >> 56u);
}

void aemi_keccak_f1600_scalar(uint64_t st[25]) {
    uint64_t aba = st[0], abe = st[1], abi = st[2], abo = st[3], abu = st[4];
    uint64_t aga = st[5], age = st[6], agi = st[7], ago = st[8], agu = st[9];
    uint64_t aka = st[10], ake = st[11], aki = st[12], ako = st[13], aku = st[14];
    uint64_t ama = st[15], ame = st[16], ami = st[17], amo = st[18], amu = st[19];
    uint64_t asa = st[20], ase = st[21], asi = st[22], aso = st[23], asu = st[24];

    for (size_t round = 0; round < 24; round += 2) {
        // Round 0
        uint64_t bca = aba ^ aga ^ aka ^ ama ^ asa;
        uint64_t bce = abe ^ age ^ ake ^ ame ^ ase;
        uint64_t bci = abi ^ agi ^ aki ^ ami ^ asi;
        uint64_t bco = abo ^ ago ^ ako ^ amo ^ aso;
        uint64_t bcu = abu ^ agu ^ aku ^ amu ^ asu;

        uint64_t da = bcu ^ rol64(bce, 1u);
        uint64_t de = bca ^ rol64(bci, 1u);
        uint64_t di = bce ^ rol64(bco, 1u);
        uint64_t do_ = bci ^ rol64(bcu, 1u);
        uint64_t du = bco ^ rol64(bca, 1u);

        aba ^= da; bca = aba;
        age ^= de; bce = rol64(age, 44u);
        aki ^= di; bci = rol64(aki, 43u);
        amo ^= do_; bco = rol64(amo, 21u);
        asu ^= du; bcu = rol64(asu, 14u);
        uint64_t eba = bca ^ ((~bce) & bci) ^ keccak_rc[round];
        uint64_t ebe = bce ^ ((~bci) & bco);
        uint64_t ebi = bci ^ ((~bco) & bcu);
        uint64_t ebo = bco ^ ((~bcu) & bca);
        uint64_t ebu = bcu ^ ((~bca) & bce);

        abo ^= do_; bca = rol64(abo, 28u);
        agu ^= du; bce = rol64(agu, 20u);
        aka ^= da; bci = rol64(aka, 3u);
        ame ^= de; bco = rol64(ame, 45u);
        asi ^= di; bcu = rol64(asi, 61u);
        uint64_t ega = bca ^ ((~bce) & bci);
        uint64_t ege = bce ^ ((~bci) & bco);
        uint64_t egi = bci ^ ((~bco) & bcu);
        uint64_t ego = bco ^ ((~bcu) & bca);
        uint64_t egu = bcu ^ ((~bca) & bce);

        abe ^= de; bca = rol64(abe, 1u);
        agi ^= di; bce = rol64(agi, 6u);
        ako ^= do_; bci = rol64(ako, 25u);
        amu ^= du; bco = rol64(amu, 8u);
        asa ^= da; bcu = rol64(asa, 18u);
        uint64_t eka = bca ^ ((~bce) & bci);
        uint64_t eke = bce ^ ((~bci) & bco);
        uint64_t eki = bci ^ ((~bco) & bcu);
        uint64_t eko = bco ^ ((~bcu) & bca);
        uint64_t eku = bcu ^ ((~bca) & bce);

        abu ^= du; bca = rol64(abu, 27u);
        aga ^= da; bce = rol64(aga, 36u);
        ake ^= de; bci = rol64(ake, 10u);
        ami ^= di; bco = rol64(ami, 15u);
        aso ^= do_; bcu = rol64(aso, 56u);
        uint64_t ema = bca ^ ((~bce) & bci);
        uint64_t eme = bce ^ ((~bci) & bco);
        uint64_t emi = bci ^ ((~bco) & bcu);
        uint64_t emo = bco ^ ((~bcu) & bca);
        uint64_t emu = bcu ^ ((~bca) & bce);

        abi ^= di; bca = rol64(abi, 62u);
        ago ^= do_; bce = rol64(ago, 55u);
        aku ^= du; bci = rol64(aku, 39u);
        ama ^= da; bco = rol64(ama, 41u);
        ase ^= de; bcu = rol64(ase, 2u);
        uint64_t esa = bca ^ ((~bce) & bci);
        uint64_t ese = bce ^ ((~bci) & bco);
        uint64_t esi = bci ^ ((~bco) & bcu);
        uint64_t eso = bco ^ ((~bcu) & bca);
        uint64_t esu = bcu ^ ((~bca) & bce);

        // Round 1
        bca = eba ^ ega ^ eka ^ ema ^ esa;
        bce = ebe ^ ege ^ eke ^ eme ^ ese;
        bci = ebi ^ egi ^ eki ^ emi ^ esi;
        bco = ebo ^ ego ^ eko ^ emo ^ eso;
        bcu = ebu ^ egu ^ eku ^ emu ^ esu;

        da = bcu ^ rol64(bce, 1u);
        de = bca ^ rol64(bci, 1u);
        di = bce ^ rol64(bco, 1u);
        do_ = bci ^ rol64(bcu, 1u);
        du = bco ^ rol64(bca, 1u);

        eba ^= da; bca = eba;
        ege ^= de; bce = rol64(ege, 44u);
        eki ^= di; bci = rol64(eki, 43u);
        emo ^= do_; bco = rol64(emo, 21u);
        esu ^= du; bcu = rol64(esu, 14u);
        aba = bca ^ ((~bce) & bci) ^ keccak_rc[round + 1u];
        abe = bce ^ ((~bci) & bco);
        abi = bci ^ ((~bco) & bcu);
        abo = bco ^ ((~bcu) & bca);
        abu = bcu ^ ((~bca) & bce);

        ebo ^= do_; bca = rol64(ebo, 28u);
        egu ^= du; bce = rol64(egu, 20u);
        eka ^= da; bci = rol64(eka, 3u);
        eme ^= de; bco = rol64(eme, 45u);
        esi ^= di; bcu = rol64(esi, 61u);
        aga = bca ^ ((~bce) & bci);
        age = bce ^ ((~bci) & bco);
        agi = bci ^ ((~bco) & bcu);
        ago = bco ^ ((~bcu) & bca);
        agu = bcu ^ ((~bca) & bce);

        ebe ^= de; bca = rol64(ebe, 1u);
        egi ^= di; bce = rol64(egi, 6u);
        eko ^= do_; bci = rol64(eko, 25u);
        emu ^= du; bco = rol64(emu, 8u);
        esa ^= da; bcu = rol64(esa, 18u);
        aka = bca ^ ((~bce) & bci);
        ake = bce ^ ((~bci) & bco);
        aki = bci ^ ((~bco) & bcu);
        ako = bco ^ ((~bcu) & bca);
        aku = bcu ^ ((~bca) & bce);

        ebu ^= du; bca = rol64(ebu, 27u);
        ega ^= da; bce = rol64(ega, 36u);
        eke ^= de; bci = rol64(eke, 10u);
        emi ^= di; bco = rol64(emi, 15u);
        eso ^= do_; bcu = rol64(eso, 56u);
        ama = bca ^ ((~bce) & bci);
        ame = bce ^ ((~bci) & bco);
        ami = bci ^ ((~bco) & bcu);
        amo = bco ^ ((~bcu) & bca);
        amu = bcu ^ ((~bca) & bce);

        ebi ^= di; bca = rol64(ebi, 62u);
        ego ^= do_; bce = rol64(ego, 55u);
        eku ^= du; bci = rol64(eku, 39u);
        ema ^= da; bco = rol64(ema, 41u);
        ese ^= de; bcu = rol64(ese, 2u);
        asa = bca ^ ((~bce) & bci);
        ase = bce ^ ((~bci) & bco);
        asi = bci ^ ((~bco) & bcu);
        aso = bco ^ ((~bcu) & bca);
        asu = bcu ^ ((~bca) & bce);
    }

    st[0] = aba; st[1] = abe; st[2] = abi; st[3] = abo; st[4] = abu;
    st[5] = aga; st[6] = age; st[7] = agi; st[8] = ago; st[9] = agu;
    st[10] = aka; st[11] = ake; st[12] = aki; st[13] = ako; st[14] = aku;
    st[15] = ama; st[16] = ame; st[17] = ami; st[18] = amo; st[19] = amu;
    st[20] = asa; st[21] = ase; st[22] = asi; st[23] = aso; st[24] = asu;
}

void aemi_keccak_f1600_x2_scalar(uint64_t s0[25], uint64_t s1[25]) {
    aemi_keccak_f1600_scalar(s0);
    aemi_keccak_f1600_scalar(s1);
}

void aemi_keccak_f1600_x4_scalar(uint64_t s0[25], uint64_t s1[25], uint64_t s2[25], uint64_t s3[25]) {
    aemi_keccak_f1600_scalar(s0);
    aemi_keccak_f1600_scalar(s1);
    aemi_keccak_f1600_scalar(s2);
    aemi_keccak_f1600_scalar(s3);
}

static void keccak_absorb_once(uint64_t st[25], size_t rate, const uint8_t *in, size_t inlen, uint8_t domain) {
    memset(st, 0, 25u * sizeof(uint64_t));
    while (inlen >= rate) {
        for (size_t i = 0; i < rate / 8u; i++) {
            st[i] ^= load64_le(in + 8u * i);
        }
        aemi_keccak_f1600_scalar(st);
        in += rate;
        inlen -= rate;
    }
    uint8_t block[200];
    memset(block, 0, rate);
    if (inlen > 0u) {
        memcpy(block, in, inlen);
    }
    block[inlen] = domain;
    block[rate - 1u] |= 0x80u;
    for (size_t i = 0; i < rate / 8u; i++) {
        st[i] ^= load64_le(block + 8u * i);
    }
    aemi_mlkem_wipe(block, sizeof(block));
}

static void keccak_squeezeblocks(uint8_t *out, size_t nblocks, uint64_t st[25], size_t rate) {
    while (nblocks > 0u) {
        aemi_keccak_f1600_scalar(st);
        for (size_t i = 0; i < rate / 8u; i++) {
            store64_le(out + 8u * i, st[i]);
        }
        out += rate;
        nblocks--;
    }
}

static void keccak_squeeze(uint8_t *out, size_t outlen, uint64_t st[25], size_t rate) {
    while (outlen >= rate) {
        aemi_keccak_f1600_scalar(st);
        for (size_t i = 0; i < rate / 8u; i++) {
            store64_le(out + 8u * i, st[i]);
        }
        out += rate;
        outlen -= rate;
    }
    if (outlen > 0u) {
        uint8_t block[200];
        aemi_keccak_f1600_scalar(st);
        for (size_t i = 0; i < rate / 8u; i++) {
            store64_le(block + 8u * i, st[i]);
        }
        memcpy(out, block, outlen);
        aemi_mlkem_wipe(block, sizeof(block));
    }
}

void aemi_shake128_absorb_once(aemi_keccak_state_t *st, const uint8_t *in, size_t inlen) {
    keccak_absorb_once(st->s, AEMI_KECCAK_RATE_SHAKE128, in, inlen, 0x1fu);
}

void aemi_shake128_squeezeblocks(uint8_t *out, size_t nblocks, aemi_keccak_state_t *st) {
    keccak_squeezeblocks(out, nblocks, st->s, AEMI_KECCAK_RATE_SHAKE128);
}

void aemi_shake256_absorb_once(aemi_keccak_state_t *st, const uint8_t *in, size_t inlen) {
    keccak_absorb_once(st->s, AEMI_KECCAK_RATE_SHAKE256, in, inlen, 0x1fu);
}

void aemi_shake256_squeezeblocks(uint8_t *out, size_t nblocks, aemi_keccak_state_t *st) {
    keccak_squeezeblocks(out, nblocks, st->s, AEMI_KECCAK_RATE_SHAKE256);
}

void aemi_sha3_256(uint8_t out[32], const uint8_t *input, size_t input_len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint64_t st[25];
    keccak_absorb_once(st, AEMI_KECCAK_RATE_SHA3_256, input, input_len, 0x06u);
    keccak_squeeze(out, 32u, st, AEMI_KECCAK_RATE_SHA3_256);
    aemi_mlkem_wipe(st, sizeof(st));
    aemi_cpu_timing_safe_end(token);
}

void aemi_sha3_512(uint8_t out[64], const uint8_t *input, size_t input_len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint64_t st[25];
    keccak_absorb_once(st, AEMI_KECCAK_RATE_SHA3_512, input, input_len, 0x06u);
    keccak_squeeze(out, 64u, st, AEMI_KECCAK_RATE_SHA3_512);
    aemi_mlkem_wipe(st, sizeof(st));
    aemi_cpu_timing_safe_end(token);
}

void aemi_shake128(uint8_t *out, size_t out_len, const uint8_t *input, size_t input_len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint64_t st[25];
    keccak_absorb_once(st, AEMI_KECCAK_RATE_SHAKE128, input, input_len, 0x1fu);
    keccak_squeeze(out, out_len, st, AEMI_KECCAK_RATE_SHAKE128);
    aemi_mlkem_wipe(st, sizeof(st));
    aemi_cpu_timing_safe_end(token);
}

void aemi_shake256(uint8_t *out, size_t out_len, const uint8_t *input, size_t input_len) {
    const aemi_timing_token_t token = aemi_cpu_timing_safe_begin();
    uint64_t st[25];
    keccak_absorb_once(st, AEMI_KECCAK_RATE_SHAKE256, input, input_len, 0x1fu);
    keccak_squeeze(out, out_len, st, AEMI_KECCAK_RATE_SHAKE256);
    aemi_mlkem_wipe(st, sizeof(st));
    aemi_cpu_timing_safe_end(token);
}
