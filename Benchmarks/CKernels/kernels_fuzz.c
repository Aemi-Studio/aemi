//
//  kernels_fuzz.c
//  libFuzzer target for CAemiKernels' scanners, folding, UTF-8 and UTF-16, CRC-32C, counts, Hamming, sets, pair sets and dates:
//  the first byte picks a kernel, the next ones its parameters, the rest is the input. Every backend must agree with the
//  scalar reference on any input; buffers are exact-size heap allocations, so with AddressSanitizer a stray access is a
//  finding. Run by Scripts/kernels-fuzz.sh.
//
#include "CAemiKernels.h"

#include <stdlib.h>
#include <string.h>

#define REQUIRE(cond)                                                                                                            \
    do {                                                                                                                         \
        if (!(cond)) __builtin_trap();                                                                                           \
    } while (0)

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 8) return 0;
    const uint8_t kind = data[0], p1 = data[1], p2 = data[2], p3 = data[3], p4 = data[4], p5 = data[5], p6 = data[6];
    data += 7;
    size -= 7;
    uint8_t *buf = malloc(size ? size : 1);
    if (size) memcpy(buf, data, size);
    switch (kind % 15) {
        case 0: {
            const size_t r = aemi_index_of_string_stop_scalar(buf, size, p1, p2);
            REQUIRE(aemi_index_of_string_stop(buf, size, p1, p2) == r);
            REQUIRE(aemi_index_of_string_stop_sse2(buf, size, p1, p2) == r);
            REQUIRE(aemi_index_of_string_stop_avx2(buf, size, p1, p2) == r);
            REQUIRE(aemi_index_of_string_stop_neon(buf, size, p1, p2) == r);
            break;
        }
        case 1: {
            const size_t r = aemi_index_of_nonascii_scalar(buf, size);
            REQUIRE(aemi_index_of_nonascii(buf, size) == r && aemi_index_of_nonascii_sse2(buf, size) == r);
            REQUIRE(aemi_index_of_nonascii_avx2(buf, size) == r && aemi_index_of_nonascii_neon(buf, size) == r);
            break;
        }
        case 2:
            REQUIRE(aemi_index_of_any5(buf, size, p1, p2, p3, p4, p5) == aemi_index_of_any5_scalar(buf, size, p1, p2, p3, p4, p5));
            REQUIRE(aemi_index_of_control_or_any5(buf, size, p1, p2, p3, p4, p5) ==
                    aemi_index_of_control_or_any5_scalar(buf, size, p1, p2, p3, p4, p5));
            if (size <= 4096) {
                uint32_t s1_fast[4096], s1_ref[4096];
                uint8_t st1 = 0, st2 = 0;
                size_t c1 = 0, c2 = 0;
                size_t n1 = aemi_json_stage1(buf, size, 0, s1_fast, 4096, &st1, &c1);
                size_t n2 = aemi_json_stage1_scalar(buf, size, 0, s1_ref, 4096, &st2, &c2);
                REQUIRE(n1 == n2 && c1 == c2 && st1 == st2);
                if (n1 > 0) REQUIRE(memcmp(s1_fast, s1_ref, n1 * sizeof(uint32_t)) == 0);
            }
            if (size <= 4096) {
                uint8_t d1[4096], d2[4096];
                size_t c1 = aemi_copy_until_control_or_any5(d1, buf, size, p1, p2, p3, p4, p5);
                size_t c2 = aemi_copy_until_control_or_any5_scalar(d2, buf, size, p1, p2, p3, p4, p5);
                REQUIRE(c1 == c2);
                if (c1 > 0) REQUIRE(memcmp(d1, d2, c1) == 0);
            }
            REQUIRE(aemi_index_of_byte(buf, size, p1) == aemi_index_of_byte_scalar(buf, size, p1));
            break;
        case 3:
            REQUIRE(aemi_first_disallowed_text(buf, size, p1, p2 & 1) == aemi_first_disallowed_text_scalar(buf, size, p1, p2 & 1));
            break;
        case 4: {
            uint8_t *a = malloc(size + 1), *b = malloc(size + 1);
            aemi_fold_ascii_scalar(b, buf, size);
            aemi_fold_ascii(a, buf, size);
            REQUIRE(memcmp(a, b, size) == 0);
            aemi_fold_ascii_sse2(a, buf, size);
            REQUIRE(memcmp(a, b, size) == 0);
            aemi_fold_ascii_avx2(a, buf, size);
            REQUIRE(memcmp(a, b, size) == 0);
            aemi_fold_ascii_neon(a, buf, size);
            REQUIRE(memcmp(a, b, size) == 0);
            aemi_fold_ascii(buf, buf, size);  // in place
            REQUIRE(memcmp(buf, b, size) == 0);
            free(a);
            free(b);
            break;
        }
        case 5:
            REQUIRE(aemi_first_invalid_utf8(buf, size) == aemi_first_invalid_utf8_scalar(buf, size));
            break;
        case 6: {
            const uint32_t seed = (uint32_t)p1 | (uint32_t)p2 << 8 | (uint32_t)p3 << 16 | (uint32_t)p4 << 24;
            const uint32_t whole = aemi_crc32c_update_scalar(seed, buf, size);
            REQUIRE(aemi_crc32c_update(seed, buf, size) == whole);
            const size_t split = size ? (size_t)p5 * 37 % (size + 1) : 0;
            REQUIRE(aemi_crc32c_update(aemi_crc32c_update(seed, buf, split), buf + split, size - split) == whole);
            REQUIRE(aemi_bit_count(buf, size) == aemi_bit_count_scalar(buf, size));
            break;
        }
        case 7: {
            const size_t half = size / 2;
            REQUIRE(aemi_hamming_distance(buf, buf + half, half) == aemi_hamming_distance_scalar(buf, buf + half, half));
            const size_t width = p1 ? p1 : 1, count = width <= size ? size / width - (size / width > 0) : 0;
            if (count > 0) {
                uint32_t *out = malloc(count * sizeof(uint32_t));
                aemi_hamming_scan(buf, buf + width, width, count, out);
                for (size_t v = 0; v < count; v++) REQUIRE(out[v] == aemi_hamming_distance_scalar(buf, buf + width * (v + 1), width));
                free(out);
            }
            break;
        }
        case 8: {
            const size_t units = size / 2;
            uint8_t *a = malloc(units + 1), *b = malloc(units + 1);
            const size_t r = aemi_utf16le_ascii_prefix_scalar(buf, units, b);
            REQUIRE(aemi_utf16le_ascii_prefix(buf, units, a) == r && memcmp(a, b, r) == 0);
            free(a);
            free(b);
            break;
        }
        case 9: {
            // A set from the parameters: two nibble tables of any content (the kernels must agree whatever they hold).
            uint8_t lo[16], hi[16];
            for (int i = 0; i < 16; i++) {
                lo[i] = (uint8_t)((p1 >> (i % 8)) & 1 ? p2 : p3);
                hi[i] = (uint8_t)((p4 >> (i % 8)) & 1 ? p5 : p6);
            }
            REQUIRE(aemi_index_of_set(buf, size, lo, hi) == aemi_index_of_set_scalar(buf, size, lo, hi));
            break;
        }
        case 12: {
            // The complement of a set from the parameters.
            uint8_t lo[16], hi[16];
            for (int i = 0; i < 16; i++) {
                lo[i] = (uint8_t)((p1 >> (i % 8)) & 1 ? p2 : p3);
                hi[i] = (uint8_t)((p4 >> (i % 8)) & 1 ? p5 : p6);
            }
            REQUIRE(aemi_index_not_in_set(buf, size, lo, hi) == aemi_index_not_in_set_scalar(buf, size, lo, hi));
            break;
        }
        case 13: {
            // Every position of either of two bytes, with an output of any size, resumed until the input is done.
            const size_t cap = 1 + (size_t)p3 % 80;
            uint32_t *want = malloc((size + 1) * sizeof(uint32_t)), *got = malloc((size + 1) * sizeof(uint32_t)), *room = malloc(cap * sizeof(uint32_t));
            size_t want_consumed = 0, total = 0, at = 0;
            const size_t want_n = aemi_positions_of_either_scalar(buf, size, p1, p2, 0, want, size + 1, &want_consumed);
            while (at < size) {
                size_t consumed = 0;
                const size_t n = aemi_positions_of_either(buf + at, size - at, p1, p2, (uint32_t)at, room, cap, &consumed);
                REQUIRE(n <= cap && (n > 0 || consumed == size - at) && total + n <= size);
                memcpy(got + total, room, n * sizeof(uint32_t));
                total += n;
                at += consumed;
            }
            REQUIRE(total == want_n && memcmp(got, want, total * sizeof(uint32_t)) == 0);
            free(want);
            free(got);
            free(room);
            break;
        }
        case 10: {
            uint8_t table[64];
            for (int i = 0; i < 64; i++) table[i] = (uint8_t)(1u << ((i + p1) % 8)) & (uint8_t)(i % 3 == 0 ? p2 : p3);
            const size_t from = size ? (size_t)p4 % (size + 1) : 0;
            REQUIRE(aemi_pair_set_find(table, buf, size, from) == aemi_pair_set_find_scalar(table, buf, size, from));
            break;
        }
        case 14: {
            const size_t n = size / 2;
            float *a = malloc((n + 1) * sizeof(float));
            float *b = malloc((n + 1) * sizeof(float));
            float *dst = malloc((n + 1) * sizeof(float));
            float *dst_s = malloc((n + 1) * sizeof(float));
            int8_t *q = malloc(n + 1);
            for (size_t i = 0; i < n; i++) {
                a[i] = (float)((int)buf[i] - 128) / 32.0f;
                b[i] = (float)((int)buf[n + i] - 128) / 32.0f;
                q[i] = (int8_t)buf[i];
            }
            const float df = aemi_dot_f32(a, b, n), ds = aemi_dot_f32_scalar(a, b, n);
            const float dd = df > ds ? df - ds : ds - df;
            REQUIRE(dd <= 1e-2f || dd <= 1e-3f * (ds < 0 ? -ds : ds));
            const float nf = aemi_l2_norm_sq_f32(a, n), ns = aemi_l2_norm_sq_f32_scalar(a, n);
            const float nd = nf > ns ? nf - ns : ns - nf;
            REQUIRE(nd <= 1e-2f || nd <= 1e-3f * (ns < 0 ? -ns : ns));
            const float qf = aemi_dot_i8_f32(a, q, n), qs = aemi_dot_i8_f32_scalar(a, q, n);
            const float qd = qf > qs ? qf - qs : qs - qf;
            REQUIRE(qd <= 1e-2f || qd <= 1e-3f * (qs < 0 ? -qs : qs));
            const float scale = (float)((int)p1 - 128) / 32.0f;
            aemi_scale_f32(dst, a, n, scale);
            aemi_scale_f32_scalar(dst_s, a, n, scale);
            REQUIRE(n == 0 || memcmp(dst, dst_s, n * sizeof(float)) == 0);
            if (n >= 4) {
                const size_t rows = 1 + (size_t)(p2 % 9);
                const size_t dims = n / rows;
                float *cf = malloc(rows * rows * sizeof(float));
                float *cs = malloc(rows * rows * sizeof(float));
                aemi_gram_f32(a, rows, dims, cf);
                aemi_gram_f32_scalar(a, rows, dims, cs);
                for (size_t i = 0; i < rows * rows; i++) {
                    const float gd = cf[i] > cs[i] ? cf[i] - cs[i] : cs[i] - cf[i];
                    REQUIRE(gd <= 1e-2f || gd <= 1e-3f * (cs[i] < 0 ? -cs[i] : cs[i]));
                }
                free(cf);
                free(cs);
            }
            free(a);
            free(b);
            free(dst);
            free(dst_s);
            free(q);
            break;
        }
        default: {
            // A date: the input's first 20 bytes, or the canonical shape with the input's digits.
            int64_t got = 0;
            const int ok = aemi_parse_iso8601_utc(buf, size, &got);
            REQUIRE(ok == 0 || size == 20);
            if (size >= 14) {
                char text[21];
                memcpy(text, "0000-00-00T00:00:00Z", 21);
                const int at[14] = {0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18};
                for (int i = 0; i < 14; i++) text[at[i]] = (char)('0' + buf[i] % 10);
                int64_t seconds = 0;
                if (aemi_parse_iso8601_utc((const uint8_t *)text, 20, &seconds)) {
                    // Valid: every field in range, and the seconds of the day are the time's.
                    REQUIRE(((seconds % 86400) + 86400) % 86400 ==
                            ((text[11] - '0') * 10 + (text[12] - '0')) * 3600 + ((text[14] - '0') * 10 + (text[15] - '0')) * 60 +
                                (text[17] - '0') * 10 + (text[18] - '0'));
                }
            }
            break;
        }
    }
    free(buf);
    return 0;
}
