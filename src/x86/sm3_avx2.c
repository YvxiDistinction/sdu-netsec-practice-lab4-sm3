#include "sm3_avx2.h"

#include <immintrin.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum {
    SM3_LANES = 8,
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
    return ((uint32_t)input[0] << 24)
         | ((uint32_t)input[1] << 16)
         | ((uint32_t)input[2] << 8)
         | (uint32_t)input[3];
}

static void store_be32(uint8_t output[4], uint32_t value)
{
    output[0] = (uint8_t)(value >> 24);
    output[1] = (uint8_t)(value >> 16);
    output[2] = (uint8_t)(value >> 8);
    output[3] = (uint8_t)value;
}

static void store_be64(uint8_t output[8], uint64_t value)
{
    output[0] = (uint8_t)(value >> 56);
    output[1] = (uint8_t)(value >> 48);
    output[2] = (uint8_t)(value >> 40);
    output[3] = (uint8_t)(value >> 32);
    output[4] = (uint8_t)(value >> 24);
    output[5] = (uint8_t)(value >> 16);
    output[6] = (uint8_t)(value >> 8);
    output[7] = (uint8_t)value;
}

static uint32_t rotl32(uint32_t value, uint32_t count)
{
    count &= UINT32_C(31);
    if (count == 0U) {
        return value;
    }
    return (value << count) | (value >> (32U - count));
}

#define DEFINE_VECTOR_ROTL(bits)                                            \
    static __m256i rotl32_##bits(__m256i value)                             \
    {                                                                        \
        return _mm256_or_si256(_mm256_slli_epi32(value, (bits)),            \
                               _mm256_srli_epi32(value, 32 - (bits)));       \
    }

DEFINE_VECTOR_ROTL(7)
DEFINE_VECTOR_ROTL(9)
DEFINE_VECTOR_ROTL(12)
DEFINE_VECTOR_ROTL(15)
DEFINE_VECTOR_ROTL(17)
DEFINE_VECTOR_ROTL(19)
DEFINE_VECTOR_ROTL(23)

#undef DEFINE_VECTOR_ROTL

static __m256i permutation_p0(__m256i value)
{
    return _mm256_xor_si256(
        value, _mm256_xor_si256(rotl32_9(value), rotl32_17(value)));
}

static __m256i permutation_p1(__m256i value)
{
    return _mm256_xor_si256(
        value, _mm256_xor_si256(rotl32_15(value), rotl32_23(value)));
}

static __m256i load_word8(const uint8_t *blocks[SM3_LANES],
                          size_t word_offset)
{
    return _mm256_setr_epi32(
        (int32_t)load_be32(blocks[0] + word_offset),
        (int32_t)load_be32(blocks[1] + word_offset),
        (int32_t)load_be32(blocks[2] + word_offset),
        (int32_t)load_be32(blocks[3] + word_offset),
        (int32_t)load_be32(blocks[4] + word_offset),
        (int32_t)load_be32(blocks[5] + word_offset),
        (int32_t)load_be32(blocks[6] + word_offset),
        (int32_t)load_be32(blocks[7] + word_offset));
}

static __m256i majority(__m256i x, __m256i y, __m256i z)
{
    return _mm256_or_si256(
        _mm256_or_si256(_mm256_and_si256(x, y), _mm256_and_si256(x, z)),
        _mm256_and_si256(y, z));
}

static __m256i choose(__m256i x, __m256i y, __m256i z)
{
    return _mm256_or_si256(_mm256_and_si256(x, y),
                           _mm256_andnot_si256(x, z));
}

static void sm3_compress8(__m256i state[8],
                          const uint8_t *blocks[SM3_LANES])
{
    __m256i w[SM3_EXPANDED_WORDS];
    __m256i w1[SM3_ROUND_WORDS];
    __m256i a = state[0];
    __m256i b = state[1];
    __m256i c = state[2];
    __m256i d = state[3];
    __m256i e = state[4];
    __m256i f = state[5];
    __m256i g = state[6];
    __m256i h = state[7];
    size_t j;

    for (j = 0U; j < 16U; ++j) {
        w[j] = load_word8(blocks, j * 4U);
    }
    for (j = 16U; j < SM3_EXPANDED_WORDS; ++j) {
        const __m256i mixed = _mm256_xor_si256(
            _mm256_xor_si256(w[j - 16U], w[j - 9U]),
            rotl32_15(w[j - 3U]));
        w[j] = _mm256_xor_si256(
            _mm256_xor_si256(permutation_p1(mixed), rotl32_7(w[j - 13U])),
            w[j - 6U]);
    }
    for (j = 0U; j < SM3_ROUND_WORDS; ++j) {
        w1[j] = _mm256_xor_si256(w[j], w[j + 4U]);
    }

    for (j = 0U; j < SM3_ROUND_WORDS; ++j) {
        const uint32_t constant = j < 16U
                                ? UINT32_C(0x79cc4519)
                                : UINT32_C(0x7a879d8a);
        const __m256i tj = _mm256_set1_epi32(
            (int32_t)rotl32(constant, (uint32_t)j));
        const __m256i a12 = rotl32_12(a);
        const __m256i ss1 = rotl32_7(
            _mm256_add_epi32(_mm256_add_epi32(a12, e), tj));
        const __m256i ss2 = _mm256_xor_si256(ss1, a12);
        __m256i ff;
        __m256i gg;
        __m256i tt1;
        __m256i tt2;

        if (j < 16U) {
            ff = _mm256_xor_si256(a, _mm256_xor_si256(b, c));
            gg = _mm256_xor_si256(e, _mm256_xor_si256(f, g));
        } else {
            ff = majority(a, b, c);
            gg = choose(e, f, g);
        }

        tt1 = _mm256_add_epi32(
            _mm256_add_epi32(_mm256_add_epi32(ff, d), ss2), w1[j]);
        tt2 = _mm256_add_epi32(
            _mm256_add_epi32(_mm256_add_epi32(gg, h), ss1), w[j]);

        d = c;
        c = rotl32_9(b);
        b = a;
        a = tt1;
        h = g;
        g = rotl32_19(f);
        f = e;
        e = permutation_p0(tt2);
    }

    state[0] = _mm256_xor_si256(state[0], a);
    state[1] = _mm256_xor_si256(state[1], b);
    state[2] = _mm256_xor_si256(state[2], c);
    state[3] = _mm256_xor_si256(state[3], d);
    state[4] = _mm256_xor_si256(state[4], e);
    state[5] = _mm256_xor_si256(state[5], f);
    state[6] = _mm256_xor_si256(state[6], g);
    state[7] = _mm256_xor_si256(state[7], h);
}

int sm3_hash8_avx2(const uint8_t *messages[8], size_t len,
                   uint8_t digests[8][SM3_DIGEST_SIZE])
{
    __m256i state[8];
    uint8_t padding[SM3_LANES][SM3_MAX_PADDING];
    const uint8_t *blocks[SM3_LANES];
    const size_t full_blocks = len / SM3_BLOCK_SIZE;
    const size_t remainder = len % SM3_BLOCK_SIZE;
    const size_t padding_bytes = remainder < 56U
                               ? SM3_BLOCK_SIZE
                               : 2U * SM3_BLOCK_SIZE;
    const uint64_t bit_length = (uint64_t)len << 3;
    size_t block_index;
    size_t lane;
    size_t word;

    if (messages == NULL || digests == NULL) {
        return -1;
    }
    if (len != 0U) {
        for (lane = 0U; lane < SM3_LANES; ++lane) {
            if (messages[lane] == NULL) {
                return -1;
            }
        }
    }

    for (word = 0U; word < 8U; ++word) {
        state[word] = _mm256_set1_epi32((int32_t)sm3_initial_state[word]);
    }

    for (block_index = 0U; block_index < full_blocks; ++block_index) {
        for (lane = 0U; lane < SM3_LANES; ++lane) {
            blocks[lane] = messages[lane]
                         + block_index * (size_t)SM3_BLOCK_SIZE;
        }
        sm3_compress8(state, blocks);
    }

    memset(padding, 0, sizeof(padding));
    for (lane = 0U; lane < SM3_LANES; ++lane) {
        if (remainder != 0U) {
            memcpy(padding[lane],
                   messages[lane] + full_blocks * (size_t)SM3_BLOCK_SIZE,
                   remainder);
        }
        padding[lane][remainder] = UINT8_C(0x80);
        store_be64(padding[lane] + padding_bytes - 8U, bit_length);
        blocks[lane] = padding[lane];
    }
    sm3_compress8(state, blocks);

    if (padding_bytes == 2U * SM3_BLOCK_SIZE) {
        for (lane = 0U; lane < SM3_LANES; ++lane) {
            blocks[lane] = padding[lane] + SM3_BLOCK_SIZE;
        }
        sm3_compress8(state, blocks);
    }

    for (word = 0U; word < 8U; ++word) {
        uint32_t lane_words[SM3_LANES];
        _mm256_storeu_si256((__m256i *)(void *)lane_words, state[word]);
        for (lane = 0U; lane < SM3_LANES; ++lane) {
            store_be32(digests[lane] + word * 4U, lane_words[lane]);
        }
    }

    return 0;
}
