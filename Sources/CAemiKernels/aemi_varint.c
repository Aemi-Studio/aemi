//
//  aemi_varint.c
//  CAemiKernels
//
//  Masked VByte-inspired SIMD batch decoder for packed LEB128 uint32 varints
//  (Plaisance, Kurz & Lemire 2015; Lemire, Kurz & Rupp, SPE 2018).
//
//  Protobuf wire-compatible: decodes consecutive 1..5 byte LEB128 uint32 values from `src[0..<src_len]`
//  into `out[0..<out_cap]`. When a 16-byte SIMD chunk contains only single-byte varints (0..127,
//  all continuation MSBs == 0), NEON widens all 16 directly to `uint32_t` in 6 vector instructions;
//  multi-byte runs decode via unrolled 1..5 byte LEB128 without branches on short lengths.
//

#include "CAemiKernels.h"

#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#define AEMI_VARINT_NEON 1
#elif defined(__SSE2__) || defined(_M_X64) || defined(__x86_64__)
#include <emmintrin.h>
#define AEMI_VARINT_SSE2 1
#endif

int64_t aemi_varint_decode_u32_scalar(
    const uint8_t *src,
    size_t src_len,
    uint32_t *out,
    size_t out_cap,
    size_t *out_consumed
) {
    if (out_consumed) *out_consumed = 0;
    if (src_len == 0 || out_cap == 0) return 0;
    if (src == NULL || out == NULL) return -1;

    size_t pos = 0;
    size_t count = 0;
    while (pos < src_len && count < out_cap) {
        uint8_t b0 = src[pos];
        if (b0 < 0x80u) {
            out[count++] = (uint32_t)b0;
            pos += 1;
            continue;
        }
        uint32_t val = (uint32_t)(b0 & 0x7Fu);
        if (pos + 1 >= src_len) return -1;
        uint8_t b1 = src[pos + 1];
        val |= (uint32_t)(b1 & 0x7Fu) << 7;
        if (b1 < 0x80u) {
            out[count++] = val;
            pos += 2;
            continue;
        }
        if (pos + 2 >= src_len) return -1;
        uint8_t b2 = src[pos + 2];
        val |= (uint32_t)(b2 & 0x7Fu) << 14;
        if (b2 < 0x80u) {
            out[count++] = val;
            pos += 3;
            continue;
        }
        if (pos + 3 >= src_len) return -1;
        uint8_t b3 = src[pos + 3];
        val |= (uint32_t)(b3 & 0x7Fu) << 21;
        if (b3 < 0x80u) {
            out[count++] = val;
            pos += 4;
            continue;
        }
        if (pos + 4 >= src_len) return -1;
        uint8_t b4 = src[pos + 4];
        if (b4 >= 0x80u) return -1;  // > 5 bytes overflows uint32 varint
        val |= (uint32_t)(b4 & 0x0Fu) << 28;
        out[count++] = val;
        pos += 5;
    }
    if (out_consumed) *out_consumed = pos;
    return (int64_t)count;
}

int64_t aemi_varint_decode_u32(
    const uint8_t *src,
    size_t src_len,
    uint32_t *out,
    size_t out_cap,
    size_t *out_consumed
) {
    if (out_consumed) *out_consumed = 0;
    if (src_len == 0 || out_cap == 0) return 0;
    if (src == NULL || out == NULL) return -1;

    size_t pos = 0;
    size_t count = 0;

#if defined(AEMI_VARINT_NEON)
    while (pos + 16 <= src_len && count + 16 <= out_cap) {
        uint8x16_t v = vld1q_u8(src + pos);
        // If every byte has MSB == 0 (< 0x80), all 16 bytes are 1-byte varints!
        if (vmaxvq_u8(v) < 0x80u) {
            uint16x8_t lo16 = vmovl_u8(vget_low_u8(v));
            uint16x8_t hi16 = vmovl_u8(vget_high_u8(v));
            vst1q_u32(out + count + 0, vmovl_u16(vget_low_u16(lo16)));
            vst1q_u32(out + count + 4, vmovl_u16(vget_high_u16(lo16)));
            vst1q_u32(out + count + 8, vmovl_u16(vget_low_u16(hi16)));
            vst1q_u32(out + count + 12, vmovl_u16(vget_high_u16(hi16)));
            pos += 16;
            count += 16;
            continue;
        }
        // Fast decode of up to 8 values from the mixed chunk before retrying SIMD!
        size_t chunk_end = count + 8;
        while (pos < src_len && count < chunk_end) {
            uint8_t b0 = src[pos];
            if (b0 < 0x80u) {
                out[count++] = (uint32_t)b0;
                pos += 1;
                continue;
            }
            uint32_t val = (uint32_t)(b0 & 0x7Fu);
            if (pos + 1 >= src_len) return -1;
            uint8_t b1 = src[pos + 1];
            val |= (uint32_t)(b1 & 0x7Fu) << 7;
            if (b1 < 0x80u) {
                out[count++] = val;
                pos += 2;
                continue;
            }
            if (pos + 2 >= src_len) return -1;
            uint8_t b2 = src[pos + 2];
            val |= (uint32_t)(b2 & 0x7Fu) << 14;
            if (b2 < 0x80u) {
                out[count++] = val;
                pos += 3;
                continue;
            }
            if (pos + 3 >= src_len) return -1;
            uint8_t b3 = src[pos + 3];
            val |= (uint32_t)(b3 & 0x7Fu) << 21;
            if (b3 < 0x80u) {
                out[count++] = val;
                pos += 4;
                continue;
            }
            if (pos + 4 >= src_len) return -1;
            uint8_t b4 = src[pos + 4];
            if (b4 >= 0x80u) return -1;
            val |= (uint32_t)(b4 & 0x0Fu) << 28;
            out[count++] = val;
            pos += 5;
        }
    }
#elif defined(AEMI_VARINT_SSE2)
    while (pos + 16 <= src_len && count + 16 <= out_cap) {
        __m128i v = _mm_loadu_si128((const __m128i *)(src + pos));
        if (_mm_movemask_epi8(v) == 0) {
            __m128i zero = _mm_setzero_si128();
            __m128i lo16 = _mm_unpacklo_epi8(v, zero);
            __m128i hi16 = _mm_unpackhi_epi8(v, zero);
            _mm_storeu_si128((__m128i *)(out + count + 0), _mm_unpacklo_epi16(lo16, zero));
            _mm_storeu_si128((__m128i *)(out + count + 4), _mm_unpackhi_epi16(lo16, zero));
            _mm_storeu_si128((__m128i *)(out + count + 8), _mm_unpacklo_epi16(hi16, zero));
            _mm_storeu_si128((__m128i *)(out + count + 12), _mm_unpackhi_epi16(hi16, zero));
            pos += 16;
            count += 16;
            continue;
        }
        break;
    }
#endif

    if (pos < src_len && count < out_cap) {
        size_t tail_consumed = 0;
        int64_t tail = aemi_varint_decode_u32_scalar(
            src + pos, src_len - pos, out + count, out_cap - count, &tail_consumed
        );
        if (tail < 0) return tail;
        pos += tail_consumed;
        count += (size_t)tail;
    }
    if (out_consumed) *out_consumed = pos;
    return (int64_t)count;
}
