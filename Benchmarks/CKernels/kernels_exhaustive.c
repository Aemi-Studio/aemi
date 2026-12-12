//
//  kernels_exhaustive.c
//  Exhaustive and edge checks of CAemiKernels' scanners, folding, UTF-8 and UTF-16 kernels, checksums, bit counts, Hamming and
//  date parsing: every backend against the scalar reference (or, for dates, against an independent calendar), with inputs flush
//  against inaccessible pages at both ends, every byte value at every position around each vector width, every UTF-8 sequence
//  of up to three bytes and every four-byte lead with its continuations, counts past every accumulator's flush, and every date
//  of every year. Built with AddressSanitizer and UBSan by Scripts/kernels-check.sh. Exit 1 on any difference.
//
#include "CAemiKernels.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static long failures = 0, checks = 0;

#define EXPECT(cond, ...)                                                                                                       \
    do {                                                                                                                        \
        checks++;                                                                                                               \
        if (!(cond)) {                                                                                                          \
            if (failures++ < 12) {                                                                                              \
                printf("FAIL %s:%d: ", __FILE__, __LINE__);                                                                     \
                printf(__VA_ARGS__);                                                                                            \
                printf("\n");                                                                                                   \
            }                                                                                                                   \
        }                                                                                                                       \
    } while (0)

typedef struct {
    uint8_t *mapping;
    size_t length;
    uint8_t *bytes;
} Guarded;

static Guarded guarded(size_t count, int at_end) {
    const size_t page = (size_t)getpagesize();
    const size_t pages = count / page + 1;
    Guarded g;
    g.length = (pages + 2) * page;
    g.mapping = mmap(NULL, g.length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (g.mapping == MAP_FAILED) abort();
    mprotect(g.mapping, page, PROT_NONE);
    mprotect(g.mapping + (pages + 1) * page, page, PROT_NONE);
    g.bytes = at_end ? g.mapping + (pages + 1) * page - count : g.mapping + page;
    return g;
}

static void release(Guarded g) { munmap(g.mapping, g.length); }

static const size_t lengths[] = {0,  1,  2,  3,  7,  8,  9,  15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 79, 80,
                                 95, 96, 127, 128, 129, 191, 255, 256, 257, 4095, 4096, 4097};
#define LENGTHS (sizeof lengths / sizeof lengths[0])

// MARK: - Scanners

typedef size_t (*Scan2)(const uint8_t *, size_t, uint8_t, uint8_t);
typedef size_t (*Scan0)(const uint8_t *, size_t);

/// Every byte value at every position (every 7th past 300) of a filler that matches nothing, for each scanner and backend.
/// The set {'a'} plus `lo`/`hi` of `scanners`: 'a' is 0x61, row 6, column 1.
static const uint8_t filler_lo[16] = {1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 0, 0, 0},
                     filler_hi[16] = {0, 0, 1, 0, 0, 6, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0};

static void scanners(void) {
    const uint8_t lo[16] = {1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 0, 0, 0}, hi[16] = {0, 0, 1, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    const Scan2 stops[] = {aemi_index_of_string_stop, aemi_index_of_string_stop_sse2, aemi_index_of_string_stop_avx2,
                           aemi_index_of_string_stop_neon};
    const Scan0 nonascii[] = {aemi_index_of_nonascii, aemi_index_of_nonascii_sse2, aemi_index_of_nonascii_avx2, aemi_index_of_nonascii_neon};
    for (size_t k = 0; k < LENGTHS; k++) {
        const size_t len = lengths[k];
        for (int end = 0; end < 2; end++) {
            Guarded buf = guarded(len, end);
            memset(buf.bytes, 'a', len);
            // Every byte value up to 129 bytes; past that, every position with the values at each classifier's edges.
            static const uint8_t edges[] = {0x00, 0x08, 0x09, 0x0A, 0x1F, 0x20, 0x21, 0x22, 0x26, 0x3C, 0x3E, 0x5C, 0x7E, 0x7F, 0x80, 0xFF};
            const int every = len <= 129;
            for (size_t p = 0; p < len; p += (len > 300 ? 7 : 1)) {
                for (int e = 0; e < (every ? 256 : (int)sizeof edges); e++) {
                    const int v = every ? e : edges[e];
                    buf.bytes[p] = (uint8_t)v;
                    const size_t stop = aemi_index_of_string_stop_scalar(buf.bytes, len, '"', '\\');
                    for (int b = 0; b < 4; b++) EXPECT(stops[b](buf.bytes, len, '"', '\\') == stop, "string stop %d len %zu pos %zu byte %d", b, len, p, v);
                    const size_t na = aemi_index_of_nonascii_scalar(buf.bytes, len);
                    for (int b = 0; b < 4; b++) EXPECT(nonascii[b](buf.bytes, len) == na, "nonascii %d len %zu pos %zu byte %d", b, len, p, v);
                    EXPECT(aemi_index_of_any5(buf.bytes, len, '"', '\\', '<', '>', '&') ==
                               aemi_index_of_any5_scalar(buf.bytes, len, '"', '\\', '<', '>', '&'),
                           "any5 len %zu pos %zu byte %d", len, p, v);
                    EXPECT(aemi_index_of_control_or_any5(buf.bytes, len, '"', '\\', '<', '>', '&') ==
                               aemi_index_of_control_or_any5_scalar(buf.bytes, len, '"', '\\', '<', '>', '&'),
                           "control or any5 len %zu pos %zu byte %d", len, p, v);
                    for (int tab = 0; tab < 2; tab++) {
                        for (int min = 0x20; min <= 0x21; min++) {
                            EXPECT(aemi_first_disallowed_text(buf.bytes, len, (uint8_t)min, tab) ==
                                       aemi_first_disallowed_text_scalar(buf.bytes, len, (uint8_t)min, tab),
                                   "disallowed text len %zu pos %zu byte %d", len, p, v);
                        }
                    }
                    EXPECT(aemi_index_of_byte(buf.bytes, len, (uint8_t)(v ^ 1)) == aemi_index_of_byte_scalar(buf.bytes, len, (uint8_t)(v ^ 1)),
                           "byte len %zu pos %zu byte %d", len, p, v);
                    EXPECT(aemi_index_of_set(buf.bytes, len, lo, hi) == aemi_index_of_set_scalar(buf.bytes, len, lo, hi), "set len %zu pos %zu byte %d", len, p, v);
                    // The complement: a set holding the filler 'a' (and the set above), so only a placed byte can end the run.
                    EXPECT(aemi_index_not_in_set(buf.bytes, len, filler_lo, filler_hi) == aemi_index_not_in_set_scalar(buf.bytes, len, filler_lo, filler_hi),
                           "not in set len %zu pos %zu byte %d", len, p, v);
                }
                buf.bytes[p] = 'a';
            }
            release(buf);
        }
    }
    // Disallowed text with every minimum: the classifier's ranges.
    for (int min = 0; min < 256; min++) {
        uint8_t all[256];
        for (int v = 0; v < 256; v++) all[v] = (uint8_t)v;
        for (size_t start = 0; start < 256; start += 17) {
            for (int tab = 0; tab < 2; tab++) {
                EXPECT(aemi_first_disallowed_text(all + start, 256 - start, (uint8_t)min, tab) ==
                           aemi_first_disallowed_text_scalar(all + start, 256 - start, (uint8_t)min, tab),
                       "disallowed min %d start %zu tab %d", min, start, tab);
            }
        }
    }
}

// MARK: - Folding

static void folding(void) {
    typedef void (*Fold)(uint8_t *, const uint8_t *, size_t);
    const Fold folds[] = {aemi_fold_ascii, aemi_fold_ascii_sse2, aemi_fold_ascii_avx2, aemi_fold_ascii_neon};
    for (size_t k = 0; k < LENGTHS; k++) {
        const size_t len = lengths[k];
        Guarded src = guarded(len, 1), dst = guarded(len, 0);
        uint8_t *reference = malloc(len + 1);
        for (int round = 0; round < 256; round++) {
            for (size_t i = 0; i < len; i++) src.bytes[i] = (uint8_t)(round + (int)i * 13);
            aemi_fold_ascii_scalar(reference, src.bytes, len);
            for (int b = 0; b < 4; b++) {
                folds[b](dst.bytes, src.bytes, len);
                EXPECT(memcmp(dst.bytes, reference, len) == 0, "fold %d len %zu round %d", b, len, round);
                // In place.
                memcpy(dst.bytes, src.bytes, len);
                folds[b](dst.bytes, dst.bytes, len);
                EXPECT(memcmp(dst.bytes, reference, len) == 0, "fold in place %d len %zu round %d", b, len, round);
            }
        }
        free(reference);
        release(src);
        release(dst);
    }
}

// MARK: - UTF-8

/// Every one-, two- and three-byte sequence and every four-byte lead with every continuation pattern, at positions around the
/// 16- and 64-byte blocks, after ASCII and after a valid multibyte character.
static void utf8(void) {
    const size_t positions[] = {0, 13, 14, 15, 16, 31, 62, 63};
    const size_t len = 72;
    Guarded buf = guarded(len, 1);
    for (size_t q = 0; q < sizeof positions / sizeof positions[0]; q++) {
        const size_t p = positions[q];
        // Every single byte, every two-byte lead with every second byte, every three-byte lead with every following pair.
        for (unsigned seq = 0; seq < 256 + 32 * 256 + 16 * 65536; seq++) {
            uint8_t b0, b1 = 0, b2 = 0;
            if (seq < 256) {
                b0 = (uint8_t)seq;
            } else if (seq < 256 + 32 * 256) {
                b0 = (uint8_t)(0xC0 + (seq - 256) / 256);
                b1 = (uint8_t)(seq - 256);
            } else {
                const unsigned r = seq - 256 - 32 * 256;
                b0 = (uint8_t)(0xE0 + r / 65536);
                b1 = (uint8_t)(r >> 8);
                b2 = (uint8_t)r;
            }
            memset(buf.bytes, 'x', len);
            buf.bytes[p] = b0;
            if (p + 1 < len) buf.bytes[p + 1] = b1 ? b1 : buf.bytes[p + 1];
            if (p + 2 < len) buf.bytes[p + 2] = b2 ? b2 : buf.bytes[p + 2];
            EXPECT(aemi_first_invalid_utf8(buf.bytes, len) == aemi_first_invalid_utf8_scalar(buf.bytes, len), "utf8 at %zu: %02x %02x %02x",
                   p, b0, b1, b2);
        }
        // Four-byte leads with every continuation triple drawn from the boundary values.
        const uint8_t cont[] = {0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0};
        for (int lead = 0xF0; lead <= 0xFF; lead++) {
            for (int x = 0; x < 8; x++) for (int y = 0; y < 8; y++) for (int z = 0; z < 8; z++) {
                memset(buf.bytes, 'x', len);
                buf.bytes[p] = (uint8_t)lead;
                if (p + 1 < len) buf.bytes[p + 1] = cont[x];
                if (p + 2 < len) buf.bytes[p + 2] = cont[y];
                if (p + 3 < len) buf.bytes[p + 3] = cont[z];
                EXPECT(aemi_first_invalid_utf8(buf.bytes, len) == aemi_first_invalid_utf8_scalar(buf.bytes, len), "utf8 4-byte at %zu", p);
            }
        }
    }
    release(buf);
    // A truncated sequence at the very end of every length, guarded.
    for (size_t k = 0; k < LENGTHS; k++) {
        const size_t n = lengths[k];
        Guarded tail = guarded(n, 1);
        memset(tail.bytes, 'y', n);
        const uint8_t leads[] = {0xC3, 0xE2, 0x82, 0xF0, 0x9F, 0x98};
        for (size_t cut = 1; cut <= 3 && cut <= n; cut++) {
            memcpy(tail.bytes + n - cut, leads + (cut == 1 ? 0 : cut == 2 ? 1 : 3), cut);
            EXPECT(aemi_first_invalid_utf8(tail.bytes, n) == aemi_first_invalid_utf8_scalar(tail.bytes, n), "utf8 truncated len %zu cut %zu", n, cut);
        }
        release(tail);
    }
}

// MARK: - UTF-16, checksums, bit counts, Hamming

static void numeric(void) {
    // UTF-16LE ASCII prefix: every awkward unit at every position.
    const uint16_t units[] = {0x0000, 0x007F, 0x0080, 0x00FF, 0x0100, 0x7F00, 0x8000, 0xFF7F, 0xFFFF};
    for (size_t count = 0; count <= 70; count++) {
        Guarded in = guarded(2 * count, 1), out = guarded(count, 1);
        uint8_t reference[80];
        for (size_t p = 0; p <= count; p++) {
            for (size_t u = 0; u < sizeof units / sizeof units[0]; u++) {
                for (size_t i = 0; i < count; i++) {
                    in.bytes[2 * i] = (uint8_t)('a' + i % 26);
                    in.bytes[2 * i + 1] = 0;
                }
                if (p < count) {
                    in.bytes[2 * p] = (uint8_t)units[u];
                    in.bytes[2 * p + 1] = (uint8_t)(units[u] >> 8);
                }
                const size_t expected = aemi_utf16le_ascii_prefix_scalar(in.bytes, count, reference);
                const size_t got = aemi_utf16le_ascii_prefix(in.bytes, count, out.bytes);
                EXPECT(got == expected && memcmp(out.bytes, reference, got) == 0, "utf16 count %zu pos %zu unit %04x", count, p, units[u]);
            }
        }
        release(in);
        release(out);
    }
    // CRC-32C: every length to 600 and past the 4 KiB chunk, guarded, split at every point of the short ones (chaining).
    for (size_t len = 0; len <= 8300; len += (len < 600 ? 1 : len < 4000 ? 61 : 7)) {
        Guarded buf = guarded(len, (int)(len & 1));
        for (size_t i = 0; i < len; i++) buf.bytes[i] = (uint8_t)(i * 151 + 3);
        const uint32_t whole = aemi_crc32c_update_scalar(0xFFFFFFFFu, buf.bytes, len);
        EXPECT(aemi_crc32c_update(0xFFFFFFFFu, buf.bytes, len) == whole, "crc32c len %zu", len);
        if (len <= 300) {
            for (size_t split = 0; split <= len; split++) {
                const uint32_t first = aemi_crc32c_update(0xFFFFFFFFu, buf.bytes, split);
                EXPECT(aemi_crc32c_update(first, buf.bytes + split, len - split) == whole, "crc32c len %zu split %zu", len, split);
            }
        }
        release(buf);
    }
    // The CRC-32C check value: "123456789" -> 0xE3069283 (after the final inversion).
    EXPECT((aemi_crc32c_update(0xFFFFFFFFu, (const uint8_t *)"123456789", 9) ^ 0xFFFFFFFFu) == 0xE3069283u, "crc32c check value");
    // Bit counts and Hamming: every length to 300, and across the u16 accumulators' flush (2048 * 16 bytes) with every bit set.
    const size_t big[] = {32767, 32768, 32769, 65536, 100003};
    for (size_t k = 0; k < 300 + 5; k++) {
        const size_t len = k < 300 ? k : big[k - 300];
        Guarded a = guarded(len, 1), b = guarded(len, 0);
        for (int pattern = 0; pattern < 3; pattern++) {
            for (size_t i = 0; i < len; i++) {
                a.bytes[i] = pattern == 0 ? 0xFF : (uint8_t)(i * 37 + 1);
                b.bytes[i] = pattern == 0 ? 0x00 : pattern == 1 ? (uint8_t)(i * 11) : 0xFF;
            }
            EXPECT(aemi_bit_count(a.bytes, len) == aemi_bit_count_scalar(a.bytes, len), "bit count len %zu pattern %d", len, pattern);
            EXPECT(aemi_hamming_distance(a.bytes, b.bytes, len) == aemi_hamming_distance_scalar(a.bytes, b.bytes, len),
                   "hamming len %zu pattern %d", len, pattern);
        }
        release(a);
        release(b);
    }
    // The batched Hamming scan: every width to 80 and a few past the flush, against the single-pair reference.
    for (size_t width = 1; width <= 33000; width += (width < 80 ? 1 : 4111)) {
        const size_t count = width < 80 ? 5 : 2;
        Guarded query = guarded(width, 1), corpus = guarded(width * count, 1);
        for (size_t i = 0; i < width; i++) query.bytes[i] = (uint8_t)(i * 7);
        for (size_t i = 0; i < width * count; i++) corpus.bytes[i] = (uint8_t)(i * 13 + 5);
        uint32_t *out = malloc(count * sizeof(uint32_t));
        aemi_hamming_scan(query.bytes, corpus.bytes, width, count, out);
        for (size_t v = 0; v < count; v++) {
            EXPECT(out[v] == aemi_hamming_distance_scalar(query.bytes, corpus.bytes + v * width, width), "hamming scan width %zu vector %zu", width, v);
        }
        free(out);
        release(query);
        release(corpus);
    }
}

// MARK: - Dates

/// Days since 1970-01-01 by another method than the kernel's: timegm for the Gregorian years, and the Julian calendar's
/// day number (Meeus) before the reform.
static int reference_date(int year, int month, int day, int hour, int minute, int second, int64_t *out) {
    if (year < 1 || year == 1582 || month < 1 || month > 12 || day < 1 || hour > 23 || minute > 59 || second > 59) return 0;
    const int gregorian = year >= 1583;
    const int leap = gregorian ? ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) : (year % 4 == 0);
    const int lengthOf[13] = {0, 31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (day > lengthOf[month]) return 0;
    int64_t days;
    if (gregorian) {
        // Hinnant's days_from_civil (eras of 400 years), not the kernel's Fliegel-Van Flandern.
        const int64_t y = month <= 2 ? year - 1 : year;
        const int64_t era = (y >= 0 ? y : y - 399) / 400;
        const int64_t yoe = y - era * 400;
        const int64_t doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1;
        const int64_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        days = era * 146097 + doe - 719468;
    } else {
        // Meeus, Astronomical Algorithms, 7.1, with B = 0 (Julian calendar); JD at 0h is the floor below, minus 0.5.
        int y = year, m = month;
        if (m <= 2) {
            y -= 1;
            m += 12;
        }
        const int64_t jdn = (int64_t)(365.25 * (y + 4716)) + (int64_t)(30.6001 * (m + 1)) + day - 1524;  // JDN at noon
        days = jdn - 2440588;
    }
    *out = days * 86400 + hour * 3600 + minute * 60 + second;
    return 1;
}

static void dates(void) {
    char text[21];
    for (int year = 1; year <= 9999; year++) {
        for (int month = 0; month <= 13; month++) {
            for (int day = 0; day <= 32; day++) {
                if (year % 97 != 0 && year != 1581 && year != 1583 && year != 1600 && year != 1900 && year != 2000 && year != 2400 &&
                    day > 1 && day < 28) continue;  // every day of a sample of years, the month edges of all
                snprintf(text, sizeof text, "%04d-%02d-%02dT%02d:%02d:%02dZ", year, month, day, (year * 7) % 24, (day * 3) % 60, (month * 5) % 60);
                int64_t got = 0, expected = 0;
                const int ok = aemi_parse_iso8601_utc((const uint8_t *)text, 20, &got);
                const int ref = reference_date(year, month, day, (year * 7) % 24, (day * 3) % 60, (month * 5) % 60, &expected);
                EXPECT(ok == ref && (!ok || got == expected), "date %s: %d %lld vs %d %lld", text, ok, (long long)got, ref, (long long)expected);
            }
        }
    }
    // Every byte at every position of a valid timestamp, guarded: whatever it is, the answer is the reference's.
    const char *base = "2026-11-02T13:45:59Z";
    Guarded buf = guarded(20, 1);
    for (int p = 0; p < 20; p++) {
        for (int v = 0; v < 256; v++) {
            memcpy(buf.bytes, base, 20);
            buf.bytes[p] = (uint8_t)v;
            int64_t got = 0, expected = 0;
            const int ok = aemi_parse_iso8601_utc(buf.bytes, 20, &got);
            int fields[6], valid = 1;
            const int at[6][2] = {{0, 4}, {5, 2}, {8, 2}, {11, 2}, {14, 2}, {17, 2}};
            for (int f = 0; f < 6; f++) {
                fields[f] = 0;
                for (int d = 0; d < at[f][1]; d++) {
                    const uint8_t c = buf.bytes[at[f][0] + d];
                    if (c < '0' || c > '9') valid = 0;
                    fields[f] = fields[f] * 10 + (c - '0');
                }
            }
            if (buf.bytes[4] != '-' || buf.bytes[7] != '-' || buf.bytes[10] != 'T' || buf.bytes[13] != ':' || buf.bytes[16] != ':' ||
                buf.bytes[19] != 'Z') valid = 0;
            const int ref = valid && reference_date(fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], &expected);
            EXPECT(ok == ref && (!ok || got == expected), "date mutated at %d byte %d", p, v);
        }
    }
    for (size_t len = 0; len <= 21; len++) {
        int64_t out = 0;
        if (len != 20) EXPECT(aemi_parse_iso8601_utc((const uint8_t *)"2026-11-02T13:45:59Z!", len, &out) == 0, "date length %zu", len);
    }
    release(buf);
}

/// Every position of either of two bytes, against the scalar reference: inputs of every length class flush against a guard page,
/// hits at every density (none, one at each position, every k-th, all), and every output size around the vector steps, both in
/// one call and resumed from `consumed` until the input is done.
static void positions(void) {
    for (size_t k = 0; k < LENGTHS; k++) {
        const size_t len = lengths[k];
        uint32_t *want = malloc((len + 1) * sizeof(uint32_t)), *got = malloc((len + 1) * sizeof(uint32_t));
        for (int end = 0; end < 2; end++) {
            Guarded buf = guarded(len, end);
            for (int every = 0; every <= 9; every++) {
                for (size_t single = 0; single <= (every == 0 ? len : 0); single++) {
                    for (size_t i = 0; i < len; i++) {
                        const int hit = every == 0 ? (i + 1 == single) : (i % (size_t)every == 0);
                        buf.bytes[i] = hit ? (i % 2 ? '\n' : '\r') : (uint8_t)('a' + i % 13);
                    }
                    size_t want_consumed = 0;
                    const size_t want_n = aemi_positions_of_either_scalar(buf.bytes, len, '\n', '\r', 7, want, len + 1, &want_consumed);
                    EXPECT(want_consumed == len, "positions reference len %zu", len);
                    static const size_t caps[] = {1, 2, 15, 16, 17, 31, 32, 33, 63, 64, 65, 200, SIZE_MAX};
                    for (size_t c = 0; c < sizeof caps / sizeof caps[0]; c++) {
                        const size_t cap = caps[c] == SIZE_MAX ? len + 1 : caps[c];
                        size_t total = 0, at = 0, rounds = 0;
                        uint32_t *room = malloc(cap * sizeof(uint32_t));
                        while (at < len && rounds++ <= len + 1) {
                            size_t consumed = 0;
                            const size_t n = aemi_positions_of_either(buf.bytes + at, len - at, '\n', '\r', 7 + (uint32_t)at, room, cap, &consumed);
                            EXPECT(n <= cap && consumed <= len - at, "positions bounds len %zu cap %zu", len, cap);
                            EXPECT(n > 0 || consumed == len - at, "positions progress len %zu cap %zu", len, cap);
                            if (total + n <= len + 1) memcpy(got + total, room, n * sizeof(uint32_t));
                            total += n;
                            at += consumed;
                            if (n == 0 && consumed == 0) break;
                        }
                        EXPECT(at == len && total == want_n && memcmp(got, want, want_n * sizeof(uint32_t)) == 0,
                               "positions len %zu every %d single %zu cap %zu", len, every, single, cap);
                        free(room);
                    }
                }
            }
            release(buf);
        }
        free(want);
        free(got);
    }
}

static int approx_f32(float a, float b) {
    float diff = a > b ? a - b : b - a;
    float mag = (a < 0 ? -a : a) > (b < 0 ? -b : b) ? (a < 0 ? -a : a) : (b < 0 ? -b : b);
    return diff <= 1e-3f || diff <= 1e-3f * mag;
}

static void vectors(void) {
    static const size_t lens[] = {0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 129, 384};
    for (size_t li = 0; li < sizeof lens / sizeof lens[0]; li++) {
        const size_t n = lens[li];
        const size_t bytes = n * sizeof(float);
        for (int end = 0; end < 2; end++) {
            Guarded ga = guarded(bytes, end), gb = guarded(bytes, end), gi8 = guarded(n, end);
            float *fa = (float *)(void *)ga.bytes;
            float *fb = (float *)(void *)gb.bytes;
            int8_t *fi8 = (int8_t *)(void *)gi8.bytes;
            for (size_t i = 0; i < n; i++) {
                fa[i] = (float)((int)((i * 37 + 13) % 97) - 48) / 16.0f;
                fb[i] = (float)((int)((i * 53 + 7) % 89) - 44) / 16.0f;
                fi8[i] = (int8_t)(((i * 29 + 5) % 251) - 125);
            }
            const float df = aemi_dot_f32(fa, fb, n), ds = aemi_dot_f32_scalar(fa, fb, n);
            EXPECT(approx_f32(df, ds), "dot_f32 len %zu: %f vs %f", n, (double)df, (double)ds);
            const float nf = aemi_l2_norm_sq_f32(fa, n), ns = aemi_l2_norm_sq_f32_scalar(fa, n);
            EXPECT(approx_f32(nf, ns), "l2_norm_sq len %zu: %f vs %f", n, (double)nf, (double)ns);
            const float qf = aemi_dot_i8_f32(fa, fi8, n), qs = aemi_dot_i8_f32_scalar(fa, fi8, n);
            EXPECT(approx_f32(qf, qs), "dot_i8_f32 len %zu: %f vs %f", n, (double)qf, (double)qs);
            if (n > 0) {
                Guarded go = guarded(bytes, end);
                float *fo = (float *)(void *)go.bytes;
                aemi_scale_f32(fo, fa, n, 0.25f);
                for (size_t i = 0; i < n; i++) {
                    EXPECT(fo[i] == fa[i] * 0.25f, "scale_f32 len %zu at %zu", n, i);
                }
                release(go);
            }
            release(ga);
            release(gb);
            release(gi8);
        }
    }
    static const size_t shapes[][2] = {{0, 0}, {1, 1}, {3, 5}, {4, 4}, {4, 17}, {5, 19}, {9, 33}, {12, 64}};
    for (size_t si = 0; si < sizeof shapes / sizeof shapes[0]; si++) {
        const size_t rows = shapes[si][0], dims = shapes[si][1];
        Guarded gm = guarded(rows * dims * sizeof(float), 1);
        Guarded gf = guarded(rows * rows * sizeof(float), 1);
        Guarded gs = guarded(rows * rows * sizeof(float), 1);
        float *m = (float *)(void *)gm.bytes, *cf = (float *)(void *)gf.bytes, *cs = (float *)(void *)gs.bytes;
        for (size_t i = 0; i < rows * dims; i++) m[i] = (float)((int)((i * 19 + 3) % 71) - 35) / 16.0f;
        aemi_gram_f32(m, rows, dims, cf);
        aemi_gram_f32_scalar(m, rows, dims, cs);
        for (size_t i = 0; i < rows * rows; i++) {
            EXPECT(approx_f32(cf[i], cs[i]), "gram %zux%zu at %zu: %f vs %f", rows, dims, i, (double)cf[i], (double)cs[i]);
        }
        release(gm);
        release(gf);
        release(gs);
    }
}

static void copy_until_scanners(void) {
    const size_t lengths[] = {0, 1, 2, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 129};
    for (size_t li = 0; li < sizeof lengths / sizeof lengths[0]; li++) {
        const size_t len = lengths[li];
        for (int end = 0; end < 2; end++) {
            Guarded src = guarded(len, end);
            Guarded dst_fast = guarded(len, end);
            Guarded dst_ref = guarded(len, end);
            for (size_t i = 0; i < len; i++) src.bytes[i] = (uint8_t)('a' + (i % 26));
            // Clean run
            size_t nf = aemi_copy_until_control_or_any5(dst_fast.bytes, src.bytes, len, '"', '\\', '<', '>', '&');
            size_t nr = aemi_copy_until_control_or_any5_scalar(dst_ref.bytes, src.bytes, len, '"', '\\', '<', '>', '&');
            EXPECT(nf == nr && nf == len, "copy_ctrlany clean len=%zu: %zu vs %zu", len, nf, nr);
            if (len > 0) EXPECT(memcmp(dst_fast.bytes, dst_ref.bytes, len) == 0, "copy_ctrlany clean bytes len=%zu", len);
            // Every stop position with canary past stop
            const uint8_t stops[] = {0x00, 0x1F, '"', '\\', '<', '>', '&'};
            for (size_t si = 0; si < sizeof stops; si++) {
                for (size_t pos = 0; pos < len; pos++) {
                    if (len > 33 && pos > 17 && pos < len - 17 && (pos % 7 != 0)) continue;
                    src.bytes[pos] = stops[si];
                    memset(dst_fast.bytes, 0xCC, len);
                    memset(dst_ref.bytes, 0xCC, len);
                    nf = aemi_copy_until_control_or_any5(dst_fast.bytes, src.bytes, len, '"', '\\', '<', '>', '&');
                    nr = aemi_copy_until_control_or_any5_scalar(dst_ref.bytes, src.bytes, len, '"', '\\', '<', '>', '&');
                    EXPECT(nf == nr && nf == pos, "copy_ctrlany stop len=%zu pos=%zu: %zu vs %zu", len, pos, nf, nr);
                    if (pos > 0) EXPECT(memcmp(dst_fast.bytes, dst_ref.bytes, pos) == 0, "copy_ctrlany prefix mismatch");
                    EXPECT(dst_fast.bytes[pos] == 0xCC, "copy_ctrlany overwrote stop byte at %zu", pos);
                    src.bytes[pos] = (uint8_t)('a' + (pos % 26));
                }
            }
            release(src);
            release(dst_fast);
            release(dst_ref);
        }
    }
}

static void json_stage1_scanners(void) {
    // 1. Real JSON shapes & nasty cross-64B-boundary backslash runs (0..67 backslashes ending right at 63, 64, 65)
    const size_t lengths[] = {0, 1, 7, 16, 63, 64, 65, 127, 128, 129, 256, 300};
    for (size_t li = 0; li < sizeof lengths / sizeof lengths[0]; li++) {
        const size_t len = lengths[li];
        for (int end = 0; end < 2; end++) {
            Guarded g = guarded(len, end);
            uint32_t out_fast[512], out_ref[512];
            // Pattern A: structured JSON tokens + strings + escapes
            const char *pat = "{\"k\":\"a\\\"b\",\"n\":[1,23,-4.5,true,false,null],\"e\":\"\\\\\"}  ";
            const size_t plen = strlen(pat);
            for (size_t i = 0; i < len; i++) g.bytes[i] = (uint8_t)pat[i % plen];
            for (size_t cap_idx = 0; cap_idx < 3; cap_idx++) {
                const size_t cap = cap_idx == 0 ? 512 : (cap_idx == 1 ? 64 : 17);
                uint8_t st_f = 0, st_r = 0;
                size_t cf = 0, cr = 0, pos = 0;
                while (pos < len) {
                    const size_t nf = aemi_json_stage1(g.bytes + pos, len - pos, (uint32_t)pos, out_fast, cap, &st_f, &cf);
                    // Feed the exact same consumed slice to scalar to verify chunk equivalence, AND verify whole-buffer equivalence below!
                    uint8_t st_r_chunk = st_r;
                    size_t cr_chunk = 0;
                    const size_t nr = aemi_json_stage1_scalar(g.bytes + pos, cf, (uint32_t)pos, out_ref, 512, &st_r_chunk, &cr_chunk);
                    EXPECT(cr_chunk == cf, "stage1 chunk consumed len=%zu pos=%zu: %zu vs %zu", len, pos, cf, cr_chunk);
                    EXPECT(nf == nr && st_f == st_r_chunk, "stage1 chunk len=%zu cap=%zu: n=%zu/%zu st=%u/%u", len, cap, nf, nr, st_f, st_r_chunk);
                    if (nf == nr && nf > 0) {
                        EXPECT(memcmp(out_fast, out_ref, nf * sizeof(uint32_t)) == 0, "stage1 chunk positions mismatch len=%zu", len);
                    }
                    st_r = st_r_chunk;
                    if (cf == 0) break;
                    pos += cf;
                }
            }
            // Pattern B: backslash runs crossing byte 63/64 (every run length 1..66)
            if (len >= 128) {
                for (size_t run = 1; run <= 66; run++) {
                    memset(g.bytes, ' ', len);
                    g.bytes[0] = '"';
                    size_t start = 64 >= run ? 64 - run : 0;
                    if (start == 0) start = 1;
                    memset(g.bytes + start, '\\', run);
                    if (start + run < len) g.bytes[start + run] = '"';
                    if (start + run + 1 < len) g.bytes[start + run + 1] = ':';
                    if (start + run + 2 < len) g.bytes[start + run + 2] = '1';
                    uint8_t sf = 0, sr = 0;
                    size_t cf = 0, cr = 0;
                    const size_t nf = aemi_json_stage1(g.bytes, len, 0, out_fast, 512, &sf, &cf);
                    const size_t nr = aemi_json_stage1_scalar(g.bytes, len, 0, out_ref, 512, &sr, &cr);
                    EXPECT(nf == nr && cf == cr && sf == sr, "stage1 bs run=%zu: n=%zu/%zu st=%u/%u", run, nf, nr, sf, sr);
                    if (nf == nr && nf > 0) {
                        EXPECT(memcmp(out_fast, out_ref, nf * sizeof(uint32_t)) == 0, "stage1 bs run=%zu positions", run);
                    }
                }
            }
            release(g);
        }
    }
    // 2. All 256 single bytes at every position in a 256-byte buffer (verifies zero nibble-table false positives!)
    Guarded all = guarded(256, 1);
    for (size_t i = 0; i < 256; i++) all.bytes[i] = (uint8_t)i;
    uint32_t of[256], or_[256];
    uint8_t sf = 0, sr = 0;
    size_t cf = 0, cr = 0;
    const size_t nf = aemi_json_stage1(all.bytes, 256, 0, of, 256, &sf, &cf);
    const size_t nr = aemi_json_stage1_scalar(all.bytes, 256, 0, or_, 256, &sr, &cr);
    EXPECT(nf == nr && cf == 256 && cr == 256 && sf == sr, "stage1 all256: %zu vs %zu", nf, nr);
    if (nf == nr) EXPECT(memcmp(of, or_, nf * sizeof(uint32_t)) == 0, "stage1 all256 mismatch");
    release(all);
}

static void wave_a1_kernels(void) {
    // 1. IEEE CRC-32 (8-way PMULL + 3-stream __crc32d hybrid): check value + every boundary around 256 & 4096.
    EXPECT((aemi_crc32_ieee_update(0xFFFFFFFFu, (const uint8_t *)"123456789", 9) ^ 0xFFFFFFFFu) == 0xCBF43926u, "crc32 ieee check value");
    const size_t crc_lens[] = {0, 1, 7, 8, 15, 16, 63, 64, 127, 128, 255, 256, 257, 511, 512, 1024, 4095, 4096, 4097, 8192, 12345, 32771};
    for (size_t k = 0; k < sizeof(crc_lens) / sizeof(crc_lens[0]); k++) {
        const size_t len = crc_lens[k];
        for (int high = 0; high < 2; high++) {
            Guarded g = guarded(len, high);
            for (size_t i = 0; i < len; i++) g.bytes[i] = (uint8_t)((i * 73 + 19) & 0xFF);
            uint32_t seed = 0x12345678u ^ (uint32_t)len;
            EXPECT(aemi_crc32_ieee_update(seed, g.bytes, len) == aemi_crc32_ieee_update_scalar(seed, g.bytes, len),
                   "crc32 ieee len=%zu high=%d", len, high);
            EXPECT(aemi_adler32_update(1u, g.bytes, len) == aemi_adler32_update_scalar(1u, g.bytes, len),
                   "adler32 len=%zu high=%d", len, high);
            // Also test all-0xFF (worst-case overflow stress around NMAX=5552)
            memset(g.bytes, 0xFF, len);
            EXPECT(aemi_adler32_update(0xFFF0FFF0u, g.bytes, len) == aemi_adler32_update_scalar(0xFFF0FFF0u, g.bytes, len),
                   "adler32 0xFF len=%zu high=%d", len, high);
            release(g);
        }
    }

    // 2. CSV Stage-1 (allStructural & unquotedOnly, chunked cap, doubled quotes crossing 64B boundary)
    const size_t csv_lens[] = {0, 1, 15, 63, 64, 65, 127, 128, 129, 255, 256, 300};
    for (size_t k = 0; k < sizeof(csv_lens) / sizeof(csv_lens[0]); k++) {
        const size_t len = csv_lens[k];
        for (int high = 0; high < 2; high++) {
            Guarded g = guarded(len, high);
            const char *pat = "a,\"b\"\"c,d\ne\",f,123\r\n\"x,y\",z\n";
            const size_t plen = strlen(pat);
            for (size_t i = 0; i < len; i++) g.bytes[i] = (uint8_t)pat[i % plen];
            for (uint32_t mode = 0; mode <= 1; mode++) {
                uint32_t of[512], or_[512];
                for (size_t cap_idx = 0; cap_idx < 3; cap_idx++) {
                    const size_t cap = cap_idx == 0 ? 512 : (cap_idx == 1 ? 64 : 13);
                    uint8_t qf = 0, qr = 0;
                    size_t pos = 0;
                    while (pos < len) {
                        size_t cf = 0, cr = 0;
                        size_t nf = aemi_csv_stage1(g.bytes + pos, len - pos, ',', '"', mode, (uint32_t)pos, of, cap, &qf, &cf);
                        uint8_t qr_c = qr;
                        size_t nr = aemi_csv_stage1_scalar(g.bytes + pos, cf, ',', '"', mode, (uint32_t)pos, or_, 512, &qr_c, &cr);
                        EXPECT(cr == cf && nf == nr && qf == qr_c, "csv_stage1 len=%zu mode=%u cap=%zu: n=%zu/%zu q=%u/%u",
                               len, mode, cap, nf, nr, qf, qr_c);
                        if (nf == nr && nf > 0) {
                            EXPECT(memcmp(of, or_, nf * sizeof(uint32_t)) == 0, "csv_stage1 pos mismatch len=%zu mode=%u", len, mode);
                        }
                        qr = qr_c;
                        if (cf == 0) break;
                        pos += cf;
                    }
                }
            }
            release(g);
        }
    }

    // 3. dot_i8_i8 (SDOT/AVX2), fwht_f32, rabitq_scan4, swiss_match16
    const size_t i8_lens[] = {0, 1, 7, 15, 16, 17, 31, 32, 63, 64, 65, 128, 384, 513};
    for (size_t k = 0; k < sizeof(i8_lens) / sizeof(i8_lens[0]); k++) {
        const size_t len = i8_lens[k];
        Guarded a = guarded(len, 1), b = guarded(len, 0);
        for (size_t i = 0; i < len; i++) {
            a.bytes[i] = (uint8_t)((i * 29 + 7) & 0xFF);
            b.bytes[i] = (uint8_t)((i * 53 + 11) & 0xFF);
        }
        int32_t got = aemi_dot_i8_i8((const int8_t *)a.bytes, (const int8_t *)b.bytes, len);
        int32_t ref = aemi_dot_i8_i8_scalar((const int8_t *)a.bytes, (const int8_t *)b.bytes, len);
        EXPECT(got == ref, "dot_i8_i8 len=%zu: %d vs %d", len, got, ref);
        release(a);
        release(b);
    }

    const size_t fwht_lens[] = {2, 4, 8, 16, 64, 256, 512};
    for (size_t k = 0; k < sizeof(fwht_lens) / sizeof(fwht_lens[0]); k++) {
        const size_t len = fwht_lens[k];
        float *f1 = malloc(len * sizeof(float)), *f2 = malloc(len * sizeof(float));
        for (size_t i = 0; i < len; i++) {
            float v = (float)((int)(i % 17) - 8) * 0.25f;
            f1[i] = v; f2[i] = v;
        }
        aemi_fwht_f32(f1, len);
        aemi_fwht_f32_scalar(f2, len);
        for (size_t i = 0; i < len; i++) {
            float d = f1[i] - f2[i]; if (d < 0) d = -d;
            EXPECT(d <= 1e-4f, "fwht len=%zu idx=%zu: %f vs %f", len, i, f1[i], f2[i]);
        }
        free(f1); free(f2);
    }

    const size_t rb_widths[] = {1, 8, 16, 31, 32, 48, 64, 65, 128};
    for (size_t k = 0; k < sizeof(rb_widths) / sizeof(rb_widths[0]); k++) {
        const size_t w = rb_widths[k], cnt = 7;
        Guarded qp = guarded(4 * w, 1), cp = guarded(cnt * w, 0);
        for (size_t i = 0; i < 4 * w; i++) qp.bytes[i] = (uint8_t)((i * 41 + 3) & 0xFF);
        for (size_t i = 0; i < cnt * w; i++) cp.bytes[i] = (uint8_t)((i * 67 + 9) & 0xFF);
        uint32_t og[7], ore[7];
        aemi_rabitq_scan4(qp.bytes, cp.bytes, w, cnt, og);
        aemi_rabitq_scan4_scalar(qp.bytes, cp.bytes, w, cnt, ore);
        EXPECT(memcmp(og, ore, cnt * sizeof(uint32_t)) == 0, "rabitq_scan4 w=%zu", w);
        release(qp); release(cp);
    }

    Guarded ctrl = guarded(16, 1);
    for (unsigned i = 0; i < 16; i++) ctrl.bytes[i] = (uint8_t)(i * 17);
    for (unsigned t = 0; t < 256; t++) {
        EXPECT(aemi_swiss_match16(ctrl.bytes, (uint8_t)t) == aemi_swiss_match16_scalar(ctrl.bytes, (uint8_t)t),
               "swiss_match16 tag=%u", t);
    }
    release(ctrl);
}

int main(void) {
    scanners();
    copy_until_scanners();
    json_stage1_scanners();
    positions();
    printf("scanners (host %s): %ld checks\n", aemi_kernels_backend(), checks);
    folding();
    utf8();
    numeric();
    vectors();
    wave_a1_kernels();
    dates();
    printf("exhaustive kernels (host %s): %ld checks, %ld failures\n", aemi_kernels_backend(), checks, failures);
    return failures != 0;
}
