#include "sm3_neon.h"

#include <arm_neon.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum {
    SM3_NEON_LANES = 4,
    SM3_EXPANDED_WORDS = 68,
    SM3_ROUND_WORDS = 64,
    SM3_MAX_PADDING = 2 * SM3_BLOCK_SIZE
};

static const uint32_t sm3_initial_state[8] = {
    UINT32_C(0x7380166f), UINT32_C(0x4914b2b9),
    UINT32_C(0x172442d7), UINT32_C(0xda8a0600),
    UINT32_C(0xa96f30bc), UINT32_C(0x163138aa),
    UINT32_C(0xe38dee4d), UINT32_C(0xb0fb0e4e)
};

static uint32_t load_be32(const uint8_t input[4])
{
    return ((uint32_t)input[0] << 24U)
         | ((uint32_t)input[1] << 16U)
         | ((uint32_t)input[2] << 8U)
         | (uint32_t)input[3];
}

static void store_be32(uint8_t output[4], uint32_t value)
{
    output[0] = (uint8_t)(value >> 24U);
    output[1] = (uint8_t)(value >> 16U);
    output[2] = (uint8_t)(value >> 8U);
    output[3] = (uint8_t)value;
}

static void store_be64(uint8_t output[8], uint64_t value)
{
    output[0] = (uint8_t)(value >> 56U);
    output[1] = (uint8_t)(value >> 48U);
    output[2] = (uint8_t)(value >> 40U);
    output[3] = (uint8_t)(value >> 32U);
    output[4] = (uint8_t)(value >> 24U);
    output[5] = (uint8_t)(value >> 16U);
    output[6] = (uint8_t)(value >> 8U);
    output[7] = (uint8_t)value;
}

static uint32_t rotl32_scalar(uint32_t value, uint32_t count)
{
    count &= UINT32_C(31);
    if (count == 0U) {
        return value;
    }
    return (value << count) | (value >> (32U - count));
}

#define DEFINE_VECTOR_ROTL(bits)                                           \
    static uint32x4_t rotl32_##bits(uint32x4_t value)                      \
    {                                                                       \
        return vorrq_u32(vshlq_n_u32(value, (bits)),                       \
                         vshrq_n_u32(value, 32 - (bits)));                 \
    }

DEFINE_VECTOR_ROTL(7)
DEFINE_VECTOR_ROTL(9)
DEFINE_VECTOR_ROTL(12)
DEFINE_VECTOR_ROTL(15)
DEFINE_VECTOR_ROTL(17)
DEFINE_VECTOR_ROTL(19)
DEFINE_VECTOR_ROTL(23)

#undef DEFINE_VECTOR_ROTL

static uint32x4_t permutation_p0(uint32x4_t value)
{
    return veorq_u32(value,
                     veorq_u32(rotl32_9(value), rotl32_17(value)));
}

static uint32x4_t permutation_p1(uint32x4_t value)
{
    return veorq_u32(value,
                     veorq_u32(rotl32_15(value), rotl32_23(value)));
}

static uint32x4_t load_word4(const uint8_t *blocks[SM3_NEON_LANES],
                             size_t word_offset)
{
    uint32_t lane_words[SM3_NEON_LANES];
    size_t lane;

    for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
        lane_words[lane] = load_be32(blocks[lane] + word_offset);
    }
    return vld1q_u32(lane_words);
}

static uint32x4_t majority(uint32x4_t x, uint32x4_t y, uint32x4_t z)
{
    return vorrq_u32(vorrq_u32(vandq_u32(x, y), vandq_u32(x, z)),
                     vandq_u32(y, z));
}

static uint32x4_t choose(uint32x4_t x, uint32x4_t y, uint32x4_t z)
{
    return vorrq_u32(vandq_u32(x, y), vbicq_u32(z, x));
}

#if defined(__GNUC__)
#define SM3_NOINLINE __attribute__((noinline))
#else
#define SM3_NOINLINE
#endif

static SM3_NOINLINE void
sm3_compress4_neon(uint32x4_t state[8],
                   const uint8_t *blocks[SM3_NEON_LANES])
{
    uint32x4_t w[SM3_EXPANDED_WORDS];
    uint32x4_t w1[SM3_ROUND_WORDS];
    uint32x4_t a = state[0];
    uint32x4_t b = state[1];
    uint32x4_t c = state[2];
    uint32x4_t d = state[3];
    uint32x4_t e = state[4];
    uint32x4_t f = state[5];
    uint32x4_t g = state[6];
    uint32x4_t h = state[7];
    size_t j;

    for (j = 0U; j < 16U; ++j) {
        w[j] = load_word4(blocks, j * 4U);
    }
    for (j = 16U; j < SM3_EXPANDED_WORDS; ++j) {
        const uint32x4_t mixed = veorq_u32(
            veorq_u32(w[j - 16U], w[j - 9U]),
            rotl32_15(w[j - 3U]));
        w[j] = veorq_u32(
            veorq_u32(permutation_p1(mixed), rotl32_7(w[j - 13U])),
            w[j - 6U]);
    }
    for (j = 0U; j < SM3_ROUND_WORDS; ++j) {
        w1[j] = veorq_u32(w[j], w[j + 4U]);
    }

    for (j = 0U; j < SM3_ROUND_WORDS; ++j) {
        const uint32_t constant = j < 16U
                                ? UINT32_C(0x79cc4519)
                                : UINT32_C(0x7a879d8a);
        const uint32x4_t tj = vdupq_n_u32(
            rotl32_scalar(constant, (uint32_t)j));
        const uint32x4_t a12 = rotl32_12(a);
        const uint32x4_t ss1 = rotl32_7(
            vaddq_u32(vaddq_u32(a12, e), tj));
        const uint32x4_t ss2 = veorq_u32(ss1, a12);
        uint32x4_t ff;
        uint32x4_t gg;
        uint32x4_t tt1;
        uint32x4_t tt2;

        if (j < 16U) {
            ff = veorq_u32(a, veorq_u32(b, c));
            gg = veorq_u32(e, veorq_u32(f, g));
        } else {
            ff = majority(a, b, c);
            gg = choose(e, f, g);
        }

        tt1 = vaddq_u32(
            vaddq_u32(vaddq_u32(ff, d), ss2), w1[j]);
        tt2 = vaddq_u32(
            vaddq_u32(vaddq_u32(gg, h), ss1), w[j]);

        d = c;
        c = rotl32_9(b);
        b = a;
        a = tt1;
        h = g;
        g = rotl32_19(f);
        f = e;
        e = permutation_p0(tt2);
    }

    state[0] = veorq_u32(state[0], a);
    state[1] = veorq_u32(state[1], b);
    state[2] = veorq_u32(state[2], c);
    state[3] = veorq_u32(state[3], d);
    state[4] = veorq_u32(state[4], e);
    state[5] = veorq_u32(state[5], f);
    state[6] = veorq_u32(state[6], g);
    state[7] = veorq_u32(state[7], h);
}

#undef SM3_NOINLINE

int sm3_hash4_neon(const uint8_t *messages[4], size_t len,
                   uint8_t digests[4][SM3_DIGEST_SIZE])
{
    uint32x4_t state[8];
    uint8_t padding[SM3_NEON_LANES][SM3_MAX_PADDING];
    const uint8_t *blocks[SM3_NEON_LANES];
    const size_t full_blocks = len / SM3_BLOCK_SIZE;
    const size_t remainder = len % SM3_BLOCK_SIZE;
    const size_t padding_bytes = remainder < 56U
                               ? SM3_BLOCK_SIZE
                               : 2U * SM3_BLOCK_SIZE;
    const uint64_t bit_length = (uint64_t)len << 3U;
    size_t block_index;
    size_t lane;
    size_t word;

    if (messages == NULL || digests == NULL) {
        return -1;
    }
    if (len != 0U) {
        for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
            if (messages[lane] == NULL) {
                return -1;
            }
        }
    }

    for (word = 0U; word < 8U; ++word) {
        state[word] = vdupq_n_u32(sm3_initial_state[word]);
    }

    for (block_index = 0U; block_index < full_blocks; ++block_index) {
        for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
            blocks[lane] = messages[lane]
                         + block_index * (size_t)SM3_BLOCK_SIZE;
        }
        sm3_compress4_neon(state, blocks);
    }

    memset(padding, 0, sizeof(padding));
    for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
        if (remainder != 0U) {
            memcpy(padding[lane],
                   messages[lane] + full_blocks * (size_t)SM3_BLOCK_SIZE,
                   remainder);
        }
        padding[lane][remainder] = UINT8_C(0x80);
        store_be64(padding[lane] + padding_bytes - 8U, bit_length);
        blocks[lane] = padding[lane];
    }
    sm3_compress4_neon(state, blocks);

    if (padding_bytes == 2U * SM3_BLOCK_SIZE) {
        for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
            blocks[lane] = padding[lane] + SM3_BLOCK_SIZE;
        }
        sm3_compress4_neon(state, blocks);
    }

    for (word = 0U; word < 8U; ++word) {
        uint32_t lane_words[SM3_NEON_LANES];

        vst1q_u32(lane_words, state[word]);
        for (lane = 0U; lane < SM3_NEON_LANES; ++lane) {
            store_be32(digests[lane] + word * 4U, lane_words[lane]);
        }
    }

    return 0;
}
