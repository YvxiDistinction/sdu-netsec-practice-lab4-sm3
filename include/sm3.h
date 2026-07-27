#ifndef SM3_H
#define SM3_H

#include <stddef.h>
#include <stdint.h>

#define SM3_DIGEST_SIZE 32u
#define SM3_BLOCK_SIZE 64u

typedef struct sm3_ctx {
    uint32_t state[8];
    uint64_t total_len;
    uint8_t buffer[SM3_BLOCK_SIZE];
    size_t buffer_len;
} sm3_ctx;

void sm3_init(sm3_ctx *ctx);
void sm3_update(sm3_ctx *ctx, const void *data, size_t len);
void sm3_final(sm3_ctx *ctx, uint8_t digest[SM3_DIGEST_SIZE]);
void sm3_hash(const void *data, size_t len,
              uint8_t digest[SM3_DIGEST_SIZE]);

#endif
