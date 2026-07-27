#include "sm3.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>

static const uint8_t empty_digest[SM3_DIGEST_SIZE] = {
    0x1a, 0xb2, 0x1d, 0x83, 0x55, 0xcf, 0xa1, 0x7f,
    0x8e, 0x61, 0x19, 0x48, 0x31, 0xe8, 0x1a, 0x8f,
    0x22, 0xbe, 0xc8, 0xc7, 0x28, 0xfe, 0xfb, 0x74,
    0x7e, 0xd0, 0x35, 0xeb, 0x50, 0x82, 0xaa, 0x2b
};

static const uint8_t abc_digest[SM3_DIGEST_SIZE] = {
    0x66, 0xc7, 0xf0, 0xf4, 0x62, 0xee, 0xed, 0xd9,
    0xd1, 0xf2, 0xd4, 0x6b, 0xdc, 0x10, 0xe4, 0xe2,
    0x41, 0x67, 0xc4, 0x87, 0x5c, 0xf2, 0xf7, 0xa2,
    0x29, 0x7d, 0xa0, 0x2b, 0x8f, 0x4b, 0xa8, 0xe0
};

static const uint8_t abcd_16_digest[SM3_DIGEST_SIZE] = {
    0xde, 0xbe, 0x9f, 0xf9, 0x22, 0x75, 0xb8, 0xa1,
    0x38, 0x60, 0x48, 0x89, 0xc1, 0x8e, 0x5a, 0x4d,
    0x6f, 0xdb, 0x70, 0xe5, 0x38, 0x7e, 0x57, 0x65,
    0x29, 0x3d, 0xcb, 0xa3, 0x9c, 0x0c, 0x57, 0x32
};

static int report_result(const char *name, int passed)
{
    printf("%s: %s\n", passed != 0 ? "PASS" : "FAIL", name);
    return passed != 0 ? 0 : 1;
}

static int digest_matches(const uint8_t actual[SM3_DIGEST_SIZE],
                          const uint8_t expected[SM3_DIGEST_SIZE])
{
    return memcmp(actual, expected, SM3_DIGEST_SIZE) == 0;
}

static void hash_streamed(const uint8_t *data, size_t len,
                          const size_t *chunks, size_t chunk_count,
                          uint8_t digest[SM3_DIGEST_SIZE])
{
    sm3_ctx ctx;
    size_t offset = 0u;
    size_t chunk_index = 0u;

    sm3_init(&ctx);
    while (offset < len) {
        size_t chunk = chunks[chunk_index % chunk_count];

        if (chunk > len - offset) {
            chunk = len - offset;
        }
        sm3_update(&ctx, data + offset, chunk);
        offset += chunk;
        ++chunk_index;
    }
    sm3_final(&ctx, digest);
}

static int test_standard_vectors(void)
{
    static const uint8_t empty_message[1] = {0u};
    static const uint8_t abc_message[] = {'a', 'b', 'c'};
    static const uint8_t pattern[] = {'a', 'b', 'c', 'd'};
    uint8_t repeated_message[64];
    uint8_t digest[SM3_DIGEST_SIZE];
    size_t i;
    int failures = 0;

    for (i = 0u; i < sizeof(repeated_message); ++i) {
        repeated_message[i] = pattern[i % sizeof(pattern)];
    }

    sm3_hash(empty_message, 0u, digest);
    failures += report_result("standard vector: empty message",
                              digest_matches(digest, empty_digest));

    sm3_hash(abc_message, sizeof(abc_message), digest);
    failures += report_result("standard vector: \"abc\"",
                              digest_matches(digest, abc_digest));

    sm3_hash(repeated_message, sizeof(repeated_message), digest);
    failures += report_result("standard vector: \"abcd\" repeated 16 times",
                              digest_matches(digest, abcd_16_digest));

    return failures;
}

static int test_streaming(void)
{
    static const uint8_t empty_message[1] = {0u};
    static const uint8_t abc_message[] = {'a', 'b', 'c'};
    static const size_t one_byte_chunks[] = {1u};
    static const size_t mixed_chunks[] = {1u, 2u, 3u, 5u, 8u};
    static const size_t boundary_chunks[] = {31u, 1u, 32u};
    uint8_t repeated_message[64];
    uint8_t one_shot[SM3_DIGEST_SIZE];
    uint8_t streamed[SM3_DIGEST_SIZE];
    size_t i;
    int failures = 0;

    for (i = 0u; i < sizeof(repeated_message); ++i) {
        repeated_message[i] = (uint8_t)"abcd"[i % 4u];
    }

    sm3_hash(empty_message, 0u, one_shot);
    hash_streamed(empty_message, 0u, one_byte_chunks,
                  sizeof(one_byte_chunks) / sizeof(one_byte_chunks[0]),
                  streamed);
    failures += report_result("streaming: empty message",
                              digest_matches(streamed, empty_digest) &&
                              digest_matches(streamed, one_shot));

    sm3_hash(abc_message, sizeof(abc_message), one_shot);
    hash_streamed(abc_message, sizeof(abc_message), one_byte_chunks,
                  sizeof(one_byte_chunks) / sizeof(one_byte_chunks[0]),
                  streamed);
    failures += report_result("streaming: \"abc\" as 1+1+1 bytes",
                              digest_matches(streamed, abc_digest) &&
                              digest_matches(streamed, one_shot));

    sm3_hash(repeated_message, sizeof(repeated_message), one_shot);
    hash_streamed(repeated_message, sizeof(repeated_message), mixed_chunks,
                  sizeof(mixed_chunks) / sizeof(mixed_chunks[0]), streamed);
    failures += report_result("streaming: 64-byte vector with mixed chunks",
                              digest_matches(streamed, abcd_16_digest) &&
                              digest_matches(streamed, one_shot));

    hash_streamed(repeated_message, sizeof(repeated_message), boundary_chunks,
                  sizeof(boundary_chunks) / sizeof(boundary_chunks[0]),
                  streamed);
    failures += report_result("streaming: 64-byte vector as 31+1+32 bytes",
                              digest_matches(streamed, abcd_16_digest) &&
                              digest_matches(streamed, one_shot));

    return failures;
}

static int test_boundaries(void)
{
    static const size_t lengths[] = {
        0u, 1u, 55u, 56u, 63u, 64u, 65u, 127u, 128u, 129u
    };
    static const size_t one_byte_chunks[] = {1u};
    static const size_t patterned_chunks[] = {1u, 3u, 7u, 16u, 31u};
    uint8_t data[129];
    uint8_t one_shot[SM3_DIGEST_SIZE];
    uint8_t bytewise[SM3_DIGEST_SIZE];
    uint8_t patterned[SM3_DIGEST_SIZE];
    char test_name[96];
    size_t i;
    int failures = 0;

    for (i = 0u; i < sizeof(data); ++i) {
        data[i] = (uint8_t)((((uint32_t)i * UINT32_C(37)) +
                             UINT32_C(0x5a)) & UINT32_C(0xff));
    }

    for (i = 0u; i < sizeof(lengths) / sizeof(lengths[0]); ++i) {
        const size_t len = lengths[i];
        int passed;

        sm3_hash(data, len, one_shot);
        hash_streamed(data, len, one_byte_chunks,
                      sizeof(one_byte_chunks) / sizeof(one_byte_chunks[0]),
                      bytewise);
        hash_streamed(data, len, patterned_chunks,
                      sizeof(patterned_chunks) / sizeof(patterned_chunks[0]),
                      patterned);
        passed = digest_matches(one_shot, bytewise) &&
                 digest_matches(one_shot, patterned);
        (void)snprintf(test_name, sizeof(test_name),
                       "boundary length %zu: one-shot/bytewise/patterned", len);
        failures += report_result(test_name, passed);
    }

    return failures;
}

static int test_final_output_bounds(void)
{
    static const uint8_t abc_message[] = {'a', 'b', 'c'};
    uint8_t guarded[SM3_DIGEST_SIZE + 2u];
    sm3_ctx ctx;
    int passed;

    memset(guarded, 0xa5, sizeof(guarded));
    sm3_init(&ctx);
    sm3_update(&ctx, NULL, 0u);
    sm3_update(&ctx, abc_message, sizeof(abc_message));
    sm3_final(&ctx, guarded + 1u);

    passed = guarded[0] == UINT8_C(0xa5) &&
             guarded[SM3_DIGEST_SIZE + 1u] == UINT8_C(0xa5) &&
             digest_matches(guarded + 1u, abc_digest);
    return report_result("final output stays within 32-byte buffer", passed);
}

int main(void)
{
    int failures = 0;

    failures += test_standard_vectors();
    failures += test_streaming();
    failures += test_boundaries();
    failures += test_final_output_bounds();

    if (failures == 0) {
        printf("PASS: all generic SM3 correctness tests\n");
        return 0;
    }

    printf("FAIL: %d generic SM3 correctness test(s) failed\n", failures);
    return 1;
}
