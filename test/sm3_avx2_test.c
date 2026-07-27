#include "sm3.h"
#include "sm3_avx2.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    TEST_LANES = 8,
    CANARY_SIZE = 16
};

static int failures;

static void report_result(const char *name, int passed)
{
    printf("%s: %s\n", passed != 0 ? "PASS" : "FAIL", name);
    if (passed == 0) {
        ++failures;
    }
}

static void fill_message(uint8_t *message, size_t len, size_t lane)
{
    size_t i;

    for (i = 0U; i < len; ++i) {
        message[i] = (uint8_t)((i * 131U + lane * 29U + len * 7U) & 0xffU);
    }
}

static int compare_with_scalar(const uint8_t *messages[TEST_LANES],
                               size_t len,
                               uint8_t digests[TEST_LANES][SM3_DIGEST_SIZE])
{
    uint8_t expected[SM3_DIGEST_SIZE];
    size_t lane;

    for (lane = 0U; lane < TEST_LANES; ++lane) {
        sm3_hash(messages[lane], len, expected);
        if (memcmp(digests[lane], expected, SM3_DIGEST_SIZE) != 0) {
            return 0;
        }
    }
    return 1;
}

static void test_standard_vector(const char *name, const uint8_t *message,
                                 size_t len,
                                 const uint8_t expected[SM3_DIGEST_SIZE])
{
    const uint8_t *messages[TEST_LANES];
    uint8_t digests[TEST_LANES][SM3_DIGEST_SIZE];
    uint8_t scalar_digest[SM3_DIGEST_SIZE];
    size_t lane;
    int passed = 1;

    sm3_hash(message, len, scalar_digest);
    for (lane = 0U; lane < TEST_LANES; ++lane) {
        messages[lane] = message;
    }
    if (sm3_hash8_avx2(messages, len, digests) != 0) {
        passed = 0;
    } else {
        for (lane = 0U; lane < TEST_LANES; ++lane) {
            if (memcmp(digests[lane], expected, SM3_DIGEST_SIZE) != 0
                || memcmp(digests[lane], scalar_digest, SM3_DIGEST_SIZE) != 0) {
                passed = 0;
                break;
            }
        }
    }
    report_result(name, passed);
}

static void test_generated_length(const char *name, size_t len)
{
    uint8_t *storage = NULL;
    const uint8_t *messages[TEST_LANES];
    uint8_t digests[TEST_LANES][SM3_DIGEST_SIZE];
    size_t lane;
    int passed = 1;

    if (len != 0U) {
        storage = malloc(TEST_LANES * len);
        if (storage == NULL) {
            report_result(name, 0);
            return;
        }
    }

    for (lane = 0U; lane < TEST_LANES; ++lane) {
        if (len == 0U) {
            messages[lane] = NULL;
        } else {
            uint8_t *const current = storage + lane * len;
            fill_message(current, len, lane);
            messages[lane] = current;
        }
    }

    if (sm3_hash8_avx2(messages, len, digests) != 0
        || compare_with_scalar(messages, len, digests) == 0) {
        passed = 0;
    }
    report_result(name, passed);
    free(storage);
}

static void test_canaries(void)
{
    enum { CANARY_MESSAGE_SIZE = 65 };
    uint8_t messages_storage[TEST_LANES][CANARY_MESSAGE_SIZE];
    const uint8_t *messages[TEST_LANES];
    uint8_t guarded[CANARY_SIZE
                  + TEST_LANES * SM3_DIGEST_SIZE
                  + CANARY_SIZE];
    uint8_t (*digests)[SM3_DIGEST_SIZE] =
        (uint8_t (*)[SM3_DIGEST_SIZE])(void *)(guarded + CANARY_SIZE);
    size_t lane;
    size_t i;
    int passed;

    memset(guarded, 0xa5, sizeof(guarded));
    for (lane = 0U; lane < TEST_LANES; ++lane) {
        fill_message(messages_storage[lane], CANARY_MESSAGE_SIZE, lane);
        messages[lane] = messages_storage[lane];
    }

    passed = sm3_hash8_avx2(messages, CANARY_MESSAGE_SIZE, digests) == 0
          && compare_with_scalar(messages, CANARY_MESSAGE_SIZE, digests) != 0;
    for (i = 0U; i < CANARY_SIZE; ++i) {
        if (guarded[i] != UINT8_C(0xa5)
            || guarded[CANARY_SIZE + TEST_LANES * SM3_DIGEST_SIZE + i]
               != UINT8_C(0xa5)) {
            passed = 0;
        }
    }
    report_result("digest output canaries", passed);
}

static void test_invalid_parameters(void)
{
    const uint8_t byte = UINT8_C(0x42);
    const uint8_t *messages[TEST_LANES];
    uint8_t digests[TEST_LANES][SM3_DIGEST_SIZE];
    size_t lane;
    int passed;

    for (lane = 0U; lane < TEST_LANES; ++lane) {
        messages[lane] = &byte;
    }

    passed = sm3_hash8_avx2(NULL, 1U, digests) != 0
          && sm3_hash8_avx2(messages, 1U, NULL) != 0;
    messages[3] = NULL;
    passed = passed && sm3_hash8_avx2(messages, 1U, digests) != 0;
    report_result("invalid parameters rejected", passed);
}

static int avx2_is_supported(void)
{
#if defined(__GNUC__) && (defined(__x86_64__) || defined(__i386__))
    __builtin_cpu_init();
    return __builtin_cpu_supports("avx2") != 0;
#else
    return 0;
#endif
}

int main(void)
{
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
    static const size_t boundary_lengths[] = {
        0U, 1U, 55U, 56U, 63U, 64U, 65U,
        127U, 128U, 129U, 1024U, 16384U
    };
    static const uint8_t abc[] = { 'a', 'b', 'c' };
    size_t i;

    if (avx2_is_supported() == 0) {
        puts("SKIP: CPU does not support AVX2");
        return 77;
    }

    test_standard_vector("standard vector: empty", NULL, 0U, empty_digest);
    test_standard_vector("standard vector: abc", abc, sizeof(abc), abc_digest);
    test_generated_length("different messages: 3 bytes", 3U);
    test_generated_length("different messages: 64 bytes", 64U);

    for (i = 0U;
         i < sizeof(boundary_lengths) / sizeof(boundary_lengths[0]);
         ++i) {
        char name[80];
        const int written = snprintf(
            name, sizeof(name), "scalar equivalence: %zu bytes",
            boundary_lengths[i]);

        if (written < 0 || (size_t)written >= sizeof(name)) {
            report_result("boundary test name formatting", 0);
        } else {
            test_generated_length(name, boundary_lengths[i]);
        }
    }

    test_canaries();
    test_invalid_parameters();

    if (failures != 0) {
        printf("Overall: FAIL (%d failed test%s)\n",
               failures, failures == 1 ? "" : "s");
        return EXIT_FAILURE;
    }

    puts("Overall: PASS");
    return EXIT_SUCCESS;
}
