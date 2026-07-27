#include "sm3.h"

#include <string.h>

static uint32_t rotate_left32(uint32_t value, uint32_t count)
{
    count &= 31u;
    if (count == 0u) {
        return value;
    }
    return (value << count) | (value >> (32u - count));
}

static uint32_t load_be32(const uint8_t input[4])
{
    return ((uint32_t)input[0] << 24u) |
           ((uint32_t)input[1] << 16u) |
           ((uint32_t)input[2] << 8u) |
           (uint32_t)input[3];
}

static void store_be32(uint8_t output[4], uint32_t value)
{
    output[0] = (uint8_t)(value >> 24u);
    output[1] = (uint8_t)(value >> 16u);
    output[2] = (uint8_t)(value >> 8u);
    output[3] = (uint8_t)value;
}

static void store_be64(uint8_t output[8], uint64_t value)
{
    size_t i;

    for (i = 0u; i < 8u; ++i) {
        output[7u - i] = (uint8_t)(value >> (i * 8u));
    }
}

static uint32_t permutation_p0(uint32_t value)
{
    return value ^ rotate_left32(value, 9u) ^ rotate_left32(value, 17u);
}

static uint32_t permutation_p1(uint32_t value)
{
    return value ^ rotate_left32(value, 15u) ^ rotate_left32(value, 23u);
}

static uint32_t boolean_ff(uint32_t x, uint32_t y, uint32_t z, size_t round)
{
    if (round <= 15u) {
        return x ^ y ^ z;
    }
    return (x & y) | (x & z) | (y & z);
}

static uint32_t boolean_gg(uint32_t x, uint32_t y, uint32_t z, size_t round)
{
    if (round <= 15u) {
        return x ^ y ^ z;
    }
    return (x & y) | ((~x) & z);
}

static void sm3_compress(sm3_ctx *ctx, const uint8_t block[SM3_BLOCK_SIZE])
{
    uint32_t w[68];
    uint32_t w1[64];
    uint32_t a;
    uint32_t b;
    uint32_t c;
    uint32_t d;
    uint32_t e;
    uint32_t f;
    uint32_t g;
    uint32_t h;
    size_t j;

    for (j = 0u; j < 16u; ++j) {
        w[j] = load_be32(block + (j * 4u));
    }
    for (j = 16u; j < 68u; ++j) {
        w[j] = permutation_p1(w[j - 16u] ^ w[j - 9u] ^
                              rotate_left32(w[j - 3u], 15u)) ^
               rotate_left32(w[j - 13u], 7u) ^ w[j - 6u];
    }
    for (j = 0u; j < 64u; ++j) {
        w1[j] = w[j] ^ w[j + 4u];
    }

    a = ctx->state[0];
    b = ctx->state[1];
    c = ctx->state[2];
    d = ctx->state[3];
    e = ctx->state[4];
    f = ctx->state[5];
    g = ctx->state[6];
    h = ctx->state[7];

    for (j = 0u; j < 64u; ++j) {
        const uint32_t round_constant =
            (j <= 15u) ? UINT32_C(0x79cc4519) : UINT32_C(0x7a879d8a);
        const uint32_t rotated_a = rotate_left32(a, 12u);
        const uint32_t ss1 = rotate_left32(
            (uint32_t)(rotated_a + e +
                       rotate_left32(round_constant, (uint32_t)j)),
            7u);
        const uint32_t ss2 = ss1 ^ rotated_a;
        const uint32_t tt1 =
            (uint32_t)(boolean_ff(a, b, c, j) + d + ss2 + w1[j]);
        const uint32_t tt2 =
            (uint32_t)(boolean_gg(e, f, g, j) + h + ss1 + w[j]);

        d = c;
        c = rotate_left32(b, 9u);
        b = a;
        a = tt1;
        h = g;
        g = rotate_left32(f, 19u);
        f = e;
        e = permutation_p0(tt2);
    }

    ctx->state[0] ^= a;
    ctx->state[1] ^= b;
    ctx->state[2] ^= c;
    ctx->state[3] ^= d;
    ctx->state[4] ^= e;
    ctx->state[5] ^= f;
    ctx->state[6] ^= g;
    ctx->state[7] ^= h;
}

void sm3_init(sm3_ctx *ctx)
{
    ctx->state[0] = UINT32_C(0x7380166f);
    ctx->state[1] = UINT32_C(0x4914b2b9);
    ctx->state[2] = UINT32_C(0x172442d7);
    ctx->state[3] = UINT32_C(0xda8a0600);
    ctx->state[4] = UINT32_C(0xa96f30bc);
    ctx->state[5] = UINT32_C(0x163138aa);
    ctx->state[6] = UINT32_C(0xe38dee4d);
    ctx->state[7] = UINT32_C(0xb0fb0e4e);
    ctx->total_len = UINT64_C(0);
    ctx->buffer_len = 0u;
}

void sm3_update(sm3_ctx *ctx, const void *data, size_t len)
{
    const uint8_t *input = (const uint8_t *)data;

    if (len == 0u) {
        return;
    }

    ctx->total_len += (uint64_t)len;

    if (ctx->buffer_len != 0u) {
        size_t take = SM3_BLOCK_SIZE - ctx->buffer_len;

        if (take > len) {
            take = len;
        }
        memcpy(ctx->buffer + ctx->buffer_len, input, take);
        ctx->buffer_len += take;
        input += take;
        len -= take;

        if (ctx->buffer_len == SM3_BLOCK_SIZE) {
            sm3_compress(ctx, ctx->buffer);
            ctx->buffer_len = 0u;
        }
    }

    while (len >= SM3_BLOCK_SIZE) {
        sm3_compress(ctx, input);
        input += SM3_BLOCK_SIZE;
        len -= SM3_BLOCK_SIZE;
    }

    if (len != 0u) {
        memcpy(ctx->buffer, input, len);
        ctx->buffer_len = len;
    }
}

void sm3_final(sm3_ctx *ctx, uint8_t digest[SM3_DIGEST_SIZE])
{
    const uint64_t total_bits = ctx->total_len << 3u;
    size_t i;

    ctx->buffer[ctx->buffer_len++] = UINT8_C(0x80);
    if (ctx->buffer_len > 56u) {
        memset(ctx->buffer + ctx->buffer_len, 0,
               SM3_BLOCK_SIZE - ctx->buffer_len);
        sm3_compress(ctx, ctx->buffer);
        ctx->buffer_len = 0u;
    }

    memset(ctx->buffer + ctx->buffer_len, 0, 56u - ctx->buffer_len);
    store_be64(ctx->buffer + 56u, total_bits);
    sm3_compress(ctx, ctx->buffer);

    for (i = 0u; i < 8u; ++i) {
        store_be32(digest + (i * 4u), ctx->state[i]);
    }
}

void sm3_hash(const void *data, size_t len,
              uint8_t digest[SM3_DIGEST_SIZE])
{
    sm3_ctx ctx;

    sm3_init(&ctx);
    sm3_update(&ctx, data, len);
    sm3_final(&ctx, digest);
}
