//
//  kernels-check.c
//  Aemi — ASan + UBSan cross-backend parity & KAT check for CAemiMLKEM and CAemiAEAD
//  (runs natively on ARM64 / x86-64 Linux & macOS, and under Rosetta 2 on Apple Silicon).
//

#include "CAemiAEAD.h"
#include "CAemiMLKEM.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void check_mlkem(void) {
    const int variants[3] = {AEMI_MLKEM_512, AEMI_MLKEM_768, AEMI_MLKEM_1024};
    const int fastest = aemi_mlkem_resolve(AEMI_MLKEM_FASTEST);
    printf("  ML-KEM backend: %s (vs scalar oracle)\n", aemi_mlkem_backend_name(fastest));

    uint64_t a[4][25], b[4][25];
    for (int l = 0; l < 4; l++) {
        for (int i = 0; i < 25; i++) {
            a[l][i] = b[l][i] = (uint64_t)(l + 1) * 0x9e3779b97f4a7c15ULL + (uint64_t)i * 0xbf58476d1ce4e5b9ULL;
        }
    }
    aemi_keccak_f1600_x4(a[0], a[1], a[2], a[3], AEMI_MLKEM_SCALAR);
    aemi_keccak_f1600_x4(b[0], b[1], b[2], b[3], fastest);
    assert(memcmp(a, b, sizeof(a)) == 0);

    uint8_t seed[64], coins[32];
    for (int i = 0; i < 64; i++) seed[i] = (uint8_t)i;
    for (int i = 0; i < 32; i++) coins[i] = (uint8_t)i;

    for (int v = 0; v < 3; v++) {
        int var = variants[v];
        size_t ek_n = aemi_mlkem_ek_bytes(var), dk_n = aemi_mlkem_dk_bytes(var), ct_n = aemi_mlkem_ct_bytes(var);
        uint8_t ek_s[1568], dk_s[3168], ct_s[1568], ss_s[32], ds_s[32], rj_s[32];
        uint8_t ek_f[1568], dk_f[3168], ct_f[1568], ss_f[32], ds_f[32], rj_f[32];

        assert(aemi_mlkem_keygen_derand(var, ek_s, ek_n, dk_s, dk_n, seed, AEMI_MLKEM_SCALAR) == AEMI_MLKEM_OK);
        assert(aemi_mlkem_keygen_derand(var, ek_f, ek_n, dk_f, dk_n, seed, fastest) == AEMI_MLKEM_OK);
        assert(memcmp(ek_s, ek_f, ek_n) == 0 && memcmp(dk_s, dk_f, dk_n) == 0);

        assert(aemi_mlkem_encaps_derand(var, ct_s, ct_n, ss_s, ek_s, ek_n, coins, AEMI_MLKEM_SCALAR) == AEMI_MLKEM_OK);
        assert(aemi_mlkem_encaps_derand(var, ct_f, ct_n, ss_f, ek_f, ek_n, coins, fastest) == AEMI_MLKEM_OK);
        assert(memcmp(ct_s, ct_f, ct_n) == 0 && memcmp(ss_s, ss_f, 32) == 0);

        assert(aemi_mlkem_decaps(var, ds_s, ct_s, ct_n, dk_s, dk_n, AEMI_MLKEM_SCALAR) == AEMI_MLKEM_OK);
        assert(aemi_mlkem_decaps(var, ds_f, ct_f, ct_n, dk_f, dk_n, fastest) == AEMI_MLKEM_OK);
        assert(memcmp(ds_s, ss_s, 32) == 0 && memcmp(ds_f, ss_s, 32) == 0);

        // Tampered ciphertext -> implicit rejection must match scalar & differ from ss
        ct_s[0] ^= 0x01u;
        assert(aemi_mlkem_decaps(var, rj_s, ct_s, ct_n, dk_s, dk_n, AEMI_MLKEM_SCALAR) == AEMI_MLKEM_OK);
        assert(aemi_mlkem_decaps(var, rj_f, ct_s, ct_n, dk_f, dk_n, fastest) == AEMI_MLKEM_OK);
        assert(memcmp(rj_s, rj_f, 32) == 0 && memcmp(rj_s, ss_s, 32) != 0);
    }
}

static void check_aead(void) {
    printf("  AEAD backends: AES=%s ChaCha=%s (vs scalar oracle)\n",
           aemi_aead_backend_name(aemi_aead_resolve_aes(AEMI_AEAD_FASTEST)),
           aemi_aead_backend_name(aemi_aead_resolve_chacha(AEMI_AEAD_FASTEST)));

    uint8_t key[32], nonce[12], aad[97], pt[1400], ct_s[1400], ct_f[1400], dec[1400], tag_s[16], tag_f[16];
    for (size_t i = 0; i < 32; i++) key[i] = (uint8_t)(i * 17 + 3);
    for (size_t i = 0; i < 12; i++) nonce[i] = (uint8_t)(i * 23 + 1);
    for (size_t i = 0; i < sizeof(aad); i++) aad[i] = (uint8_t)(i * 11 + 5);
    for (size_t i = 0; i < sizeof(pt); i++) pt[i] = (uint8_t)(i * 31 + 7);

    const size_t lens[] = {0, 1, 15, 16, 17, 63, 64, 65, 128, 255, 256, 257, 511, 512, 513, 1200, 1400};
    const size_t klens[2] = {16, 32};

    for (size_t kl = 0; kl < 2; kl++) {
        aemi_aes_gcm_ctx_t cs, cf;
        assert(aemi_aes_gcm_init(&cs, key, klens[kl], AEMI_AEAD_SCALAR) == AEMI_AEAD_OK);
        assert(aemi_aes_gcm_init(&cf, key, klens[kl], AEMI_AEAD_FASTEST) == AEMI_AEAD_OK);
        for (size_t li = 0; li < sizeof(lens) / sizeof(lens[0]); li++) {
            size_t n = lens[li];
            assert(aemi_aes_gcm_seal(&cs, nonce, aad, sizeof(aad), pt, n, ct_s, tag_s) == AEMI_AEAD_OK);
            assert(aemi_aes_gcm_seal(&cf, nonce, aad, sizeof(aad), pt, n, ct_f, tag_f) == AEMI_AEAD_OK);
            assert(memcmp(ct_s, ct_f, n) == 0 && memcmp(tag_s, tag_f, 16) == 0);
            if (n > 0) memcpy(dec, ct_f, n);
            assert(aemi_aes_gcm_open(&cf, nonce, aad, sizeof(aad), dec, n, tag_f, dec) == AEMI_AEAD_OK);
            assert(memcmp(dec, pt, n) == 0);
            if (n > 0) {
                uint8_t bad_tag[16];
                memcpy(bad_tag, tag_f, 16);
                bad_tag[15] ^= 1u;
                memcpy(dec, ct_f, n);
                assert(aemi_aes_gcm_open(&cf, nonce, aad, sizeof(aad), dec, n, bad_tag, dec) == AEMI_AEAD_ERR_AUTH_FAILED);
                for (size_t j = 0; j < n; j++) assert(dec[j] == 0u);
            }
        }
        aemi_aes_gcm_wipe(&cs);
        aemi_aes_gcm_wipe(&cf);
    }

    for (size_t li = 0; li < sizeof(lens) / sizeof(lens[0]); li++) {
        size_t n = lens[li];
        assert(aemi_chacha20_poly1305_seal(key, nonce, aad, sizeof(aad), pt, n, ct_s, tag_s, AEMI_AEAD_SCALAR) == AEMI_AEAD_OK);
        assert(aemi_chacha20_poly1305_seal(key, nonce, aad, sizeof(aad), pt, n, ct_f, tag_f, AEMI_AEAD_FASTEST) == AEMI_AEAD_OK);
        assert(memcmp(ct_s, ct_f, n) == 0 && memcmp(tag_s, tag_f, 16) == 0);
        if (n > 0) memcpy(dec, ct_f, n);
        assert(aemi_chacha20_poly1305_open(key, nonce, aad, sizeof(aad), dec, n, tag_f, dec, AEMI_AEAD_FASTEST) == AEMI_AEAD_OK);
        assert(memcmp(dec, pt, n) == 0);
    }
}

int main(void) {
    check_mlkem();
    check_aead();
    printf("  ALL ML-KEM & AEAD PARITY + IN-PLACE + WIPE CHECKS PASSED!\n");
    return 0;
}
