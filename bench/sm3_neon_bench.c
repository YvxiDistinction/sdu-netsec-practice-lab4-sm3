#define _GNU_SOURCE

#include "sm3.h"
#include "sm3_neon.h"

#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__linux__) && defined(__aarch64__)
#include <asm/hwcap.h>
#include <sys/auxv.h>
#endif

#define BENCH_SAMPLE_COUNT 7u
#define BENCH_LANES 4u
#define TARGET_SAMPLE_SECONDS 0.14
#define MIN_SAMPLE_SECONDS 0.12
#define MAX_SAMPLE_SECONDS 0.20
#define MIN_CALIBRATION_SECONDS 0.01

typedef enum benchmark_mode {
    MODE_SCALAR_BATCH4,
    MODE_NEON_BATCH4
} benchmark_mode;

typedef struct benchmark_case {
    size_t message_bytes;
    uint8_t *storage;
    const uint8_t *messages[BENCH_LANES];
    uint8_t references[BENCH_LANES][SM3_DIGEST_SIZE];
    uint64_t checksum;
} benchmark_case;

typedef struct benchmark_result {
    size_t iterations;
    uint64_t total_bytes;
    double median_seconds;
    double min_seconds;
    double median_mib_per_second;
    double median_ns_per_byte;
    uint64_t measured_fold;
} benchmark_result;

static const char *mode_name(benchmark_mode mode)
{
    return mode == MODE_SCALAR_BATCH4 ? "scalar-batch4" : "neon-batch4";
}

static double elapsed_seconds(const struct timespec *start,
                              const struct timespec *end)
{
    const time_t seconds = end->tv_sec - start->tv_sec;
    const long nanoseconds = end->tv_nsec - start->tv_nsec;

    return (double)seconds + ((double)nanoseconds / 1000000000.0);
}

static void fill_message(uint8_t *message, size_t message_bytes, size_t lane)
{
    uint32_t state = UINT32_C(0x9e3779b9) ^
                     ((uint32_t)lane * UINT32_C(0x85ebca6b)) ^
                     (uint32_t)message_bytes;
    size_t i;

    for (i = 0u; i < message_bytes; ++i) {
        state = (state * UINT32_C(1664525)) + UINT32_C(1013904223);
        message[i] = (uint8_t)(state >> 24u);
    }
}

static uint64_t fold_bytes(uint64_t checksum, const uint8_t *data,
                           size_t data_bytes)
{
    size_t i;

    for (i = 0u; i < data_bytes; ++i) {
        checksum ^= (uint64_t)data[i];
        checksum *= UINT64_C(1099511628211);
    }
    return checksum;
}

static int neon_is_supported(void)
{
#if defined(__linux__) && defined(__aarch64__) && defined(AT_HWCAP) && \
    defined(HWCAP_ASIMD)
    return (getauxval(AT_HWCAP) & (unsigned long)HWCAP_ASIMD) != 0UL;
#else
    return 0;
#endif
}

static int digest_set_matches(const void *actual_data,
                              const void *expected_data)
{
    const uint8_t *const actual = (const uint8_t *)actual_data;
    const uint8_t *const expected = (const uint8_t *)expected_data;
    size_t lane;

    for (lane = 0u; lane < BENCH_LANES; ++lane) {
        if (memcmp(actual + lane * SM3_DIGEST_SIZE,
                   expected + lane * SM3_DIGEST_SIZE, SM3_DIGEST_SIZE) != 0) {
            fprintf(stderr, "digest mismatch in lane %zu\n", lane);
            return 0;
        }
    }
    return 1;
}

static int prepare_case(benchmark_case *current, size_t message_bytes)
{
    uint8_t neon_digests[BENCH_LANES][SM3_DIGEST_SIZE];
    size_t lane;

    if (message_bytes == 0u || message_bytes > SIZE_MAX / BENCH_LANES) {
        fprintf(stderr, "invalid message allocation size: %zu\n",
                message_bytes);
        return 0;
    }

    current->message_bytes = message_bytes;
    current->storage = (uint8_t *)malloc(message_bytes * BENCH_LANES);
    if (current->storage == NULL) {
        fprintf(stderr, "unable to allocate %zu message bytes\n",
                message_bytes * BENCH_LANES);
        return 0;
    }

    for (lane = 0u; lane < BENCH_LANES; ++lane) {
        uint8_t *const message = current->storage + lane * message_bytes;

        fill_message(message, message_bytes, lane);
        current->messages[lane] = message;
        sm3_hash(message, message_bytes, current->references[lane]);
    }

    if (sm3_hash4_neon(current->messages, message_bytes, neon_digests) != 0 ||
        digest_set_matches(neon_digests, current->references) == 0) {
        fprintf(stderr, "NEON pre-benchmark validation failed for %zu bytes\n",
                message_bytes);
        free(current->storage);
        current->storage = NULL;
        return 0;
    }

    current->checksum = fold_bytes(UINT64_C(1469598103934665603),
                                   &current->references[0][0],
                                   BENCH_LANES * SM3_DIGEST_SIZE);
    printf("VALIDATION message_bytes=%zu lanes=%u result=PASS "
           "checksum=%016" PRIx64 "\n",
           message_bytes, BENCH_LANES, current->checksum);
    return 1;
}

static int run_workload(
    benchmark_mode mode, const benchmark_case *current, size_t iterations,
    uint8_t digests[BENCH_LANES][SM3_DIGEST_SIZE], double *seconds)
{
    struct timespec start;
    struct timespec end;
    const uint8_t *messages[BENCH_LANES];
    size_t iteration;

    memcpy(messages, current->messages, sizeof(messages));
    if (clock_gettime(CLOCK_MONOTONIC_RAW, &start) != 0) {
        perror("clock_gettime start");
        return 0;
    }
    for (iteration = 0u; iteration < iterations; ++iteration) {
        if (mode == MODE_SCALAR_BATCH4) {
            size_t lane;

            for (lane = 0u; lane < BENCH_LANES; ++lane) {
                sm3_hash(current->messages[lane], current->message_bytes,
                         digests[lane]);
            }
        } else if (sm3_hash4_neon(messages,
                                  current->message_bytes, digests) != 0) {
            return 0;
        }
    }
    if (clock_gettime(CLOCK_MONOTONIC_RAW, &end) != 0) {
        perror("clock_gettime end");
        return 0;
    }

    *seconds = elapsed_seconds(&start, &end);
    return *seconds > 0.0;
}

static int calibrate_iterations(benchmark_mode mode,
                                const benchmark_case *current,
                                size_t *result_iterations)
{
    uint8_t digests[BENCH_LANES][SM3_DIGEST_SIZE];
    size_t iterations = 1u;
    size_t attempt;
    double seconds = 0.0;

    for (;;) {
        if (run_workload(mode, current, iterations, digests, &seconds) == 0 ||
            digest_set_matches(digests, current->references) == 0) {
            return 0;
        }
        if (seconds >= MIN_CALIBRATION_SECONDS) {
            break;
        }
        if (iterations > SIZE_MAX / 2u) {
            fprintf(stderr, "calibration iteration overflow\n");
            return 0;
        }
        iterations *= 2u;
    }

    for (attempt = 0u; attempt < 4u; ++attempt) {
        double estimate;
        size_t estimated_iterations;

        if (seconds >= MIN_SAMPLE_SECONDS &&
            seconds <= MAX_SAMPLE_SECONDS) {
            break;
        }
        estimate = ((double)iterations * TARGET_SAMPLE_SECONDS) / seconds;
        if (estimate > (double)SIZE_MAX) {
            fprintf(stderr, "estimated iteration count is too large\n");
            return 0;
        }
        estimated_iterations = (size_t)estimate;
        if ((double)estimated_iterations < estimate) {
            ++estimated_iterations;
        }
        if (estimated_iterations == 0u) {
            estimated_iterations = 1u;
        }
        if (estimated_iterations == iterations) {
            if (seconds < MIN_SAMPLE_SECONDS) {
                if (iterations == SIZE_MAX) {
                    fprintf(stderr, "calibration iteration overflow\n");
                    return 0;
                }
                ++estimated_iterations;
            } else if (iterations > 1u) {
                --estimated_iterations;
            }
        }
        iterations = estimated_iterations;
        if (run_workload(mode, current, iterations, digests, &seconds) == 0 ||
            digest_set_matches(digests, current->references) == 0) {
            return 0;
        }
    }

    if (seconds < MIN_SAMPLE_SECONDS || seconds > MAX_SAMPLE_SECONDS) {
        fprintf(stderr, "unable to calibrate %s at %zu bytes into "
                "the 120-200 ms interval\n",
                mode_name(mode), current->message_bytes);
        return 0;
    }

    *result_iterations = iterations;
    printf("CALIBRATION mode=%s message_bytes=%zu iterations=%zu "
           "target_seconds=%.3f calibrated_seconds=%.9f\n",
           mode_name(mode), current->message_bytes, iterations,
           TARGET_SAMPLE_SECONDS, seconds);
    return 1;
}

static void sort_samples(double samples[BENCH_SAMPLE_COUNT])
{
    size_t i;

    for (i = 1u; i < BENCH_SAMPLE_COUNT; ++i) {
        const double value = samples[i];
        size_t position = i;

        while (position > 0u && samples[position - 1u] > value) {
            samples[position] = samples[position - 1u];
            --position;
        }
        samples[position] = value;
    }
}

static double median_sample(const double samples[BENCH_SAMPLE_COUNT])
{
    return samples[BENCH_SAMPLE_COUNT / 2u];
}

static int measure_sample(
    benchmark_mode mode, const benchmark_case *current, size_t sample_number,
    size_t iterations, double samples[BENCH_SAMPLE_COUNT],
    uint64_t *measured_fold)
{
    uint8_t digests[BENCH_LANES][SM3_DIGEST_SIZE];
    const uint64_t total_bytes = (uint64_t)iterations *
                                 (uint64_t)current->message_bytes *
                                 UINT64_C(4);
    const size_t sample_index = sample_number - 1u;

    if (run_workload(mode, current, iterations, digests,
                     &samples[sample_index]) == 0 ||
        digest_set_matches(digests, current->references) == 0) {
        return 0;
    }

    *measured_fold = fold_bytes(*measured_fold, &digests[0][0],
                                BENCH_LANES * SM3_DIGEST_SIZE);
    printf("SAMPLE mode=%s message_bytes=%zu sample=%zu iterations=%zu "
           "total_bytes=%" PRIu64 " seconds=%.9f\n",
           mode_name(mode), current->message_bytes, sample_number,
           iterations, total_bytes, samples[sample_index]);
    return 1;
}

static int finalize_result(const benchmark_case *current, size_t iterations,
                           double samples[BENCH_SAMPLE_COUNT],
                           uint64_t measured_fold,
                           benchmark_result *result)
{
    double sorted_samples[BENCH_SAMPLE_COUNT];

    if (iterations > UINT64_MAX / UINT64_C(4) /
                     (uint64_t)current->message_bytes) {
        fprintf(stderr, "processed byte count overflow\n");
        return 0;
    }

    memcpy(sorted_samples, samples, sizeof(sorted_samples));
    sort_samples(sorted_samples);
    result->iterations = iterations;
    result->total_bytes = (uint64_t)iterations *
                          (uint64_t)current->message_bytes * UINT64_C(4);
    result->median_seconds = median_sample(sorted_samples);
    result->min_seconds = sorted_samples[0];
    result->median_mib_per_second =
        ((double)result->total_bytes / (1024.0 * 1024.0)) /
        result->median_seconds;
    result->median_ns_per_byte =
        (result->median_seconds * 1000000000.0) /
        (double)result->total_bytes;
    result->measured_fold = measured_fold;
    return 1;
}

static void print_result(benchmark_mode mode, const benchmark_case *current,
                         const benchmark_result *result)
{
    printf("RESULT mode=%s message_bytes=%zu iterations=%zu "
           "total_bytes=%" PRIu64 " samples=%u median_seconds=%.9f "
           "min_seconds=%.9f median_mib_per_s=%.6f "
           "median_ns_per_byte=%.6f checksum=%016" PRIx64
           " measured_fold=%016" PRIx64 "\n",
           mode_name(mode), current->message_bytes, result->iterations,
           result->total_bytes, BENCH_SAMPLE_COUNT, result->median_seconds,
           result->min_seconds, result->median_mib_per_second,
           result->median_ns_per_byte, current->checksum,
           result->measured_fold);
    printf("CSV,%s,%zu,%zu,%u,%.9f,%.9f,%.6f,%.6f,%016" PRIx64
           ",%016" PRIx64 "\n",
           mode_name(mode), current->message_bytes, result->iterations,
           BENCH_SAMPLE_COUNT, result->median_seconds, result->min_seconds,
           result->median_mib_per_second, result->median_ns_per_byte,
           current->checksum, result->measured_fold);
}

static int run_case(const benchmark_case *current)
{
    uint8_t warmup_digests[BENCH_LANES][SM3_DIGEST_SIZE];
    double scalar_samples[BENCH_SAMPLE_COUNT];
    double neon_samples[BENCH_SAMPLE_COUNT];
    benchmark_result scalar_result;
    benchmark_result neon_result;
    uint64_t scalar_fold = UINT64_C(1469598103934665603);
    uint64_t neon_fold = UINT64_C(1469598103934665603);
    size_t scalar_iterations;
    size_t neon_iterations;
    size_t sample;
    double warmup_seconds;
    double speedup_mib;
    double speedup_ns;
    double relative_difference;

    printf("\nCASE_BEGIN message_bytes=%zu lanes=%u\n",
           current->message_bytes, BENCH_LANES);

    if (run_workload(MODE_SCALAR_BATCH4, current, 1u, warmup_digests,
                     &warmup_seconds) == 0 ||
        digest_set_matches(warmup_digests, current->references) == 0) {
        return 0;
    }
    printf("WARMUP mode=scalar-batch4 message_bytes=%zu result=PASS\n",
           current->message_bytes);
    if (run_workload(MODE_NEON_BATCH4, current, 1u, warmup_digests,
                     &warmup_seconds) == 0 ||
        digest_set_matches(warmup_digests, current->references) == 0) {
        return 0;
    }
    printf("WARMUP mode=neon-batch4 message_bytes=%zu result=PASS\n",
           current->message_bytes);

    if (calibrate_iterations(MODE_SCALAR_BATCH4, current,
                             &scalar_iterations) == 0 ||
        calibrate_iterations(MODE_NEON_BATCH4, current,
                             &neon_iterations) == 0) {
        return 0;
    }

    for (sample = 1u; sample <= BENCH_SAMPLE_COUNT; ++sample) {
        if ((sample & 1u) != 0u) {
            printf("SAMPLE_ORDER message_bytes=%zu sample=%zu "
                   "first=scalar-batch4 second=neon-batch4\n",
                   current->message_bytes, sample);
            if (measure_sample(MODE_SCALAR_BATCH4, current, sample,
                               scalar_iterations, scalar_samples,
                               &scalar_fold) == 0 ||
                measure_sample(MODE_NEON_BATCH4, current, sample,
                               neon_iterations, neon_samples,
                               &neon_fold) == 0) {
                return 0;
            }
        } else {
            printf("SAMPLE_ORDER message_bytes=%zu sample=%zu "
                   "first=neon-batch4 second=scalar-batch4\n",
                   current->message_bytes, sample);
            if (measure_sample(MODE_NEON_BATCH4, current, sample,
                               neon_iterations, neon_samples,
                               &neon_fold) == 0 ||
                measure_sample(MODE_SCALAR_BATCH4, current, sample,
                               scalar_iterations, scalar_samples,
                               &scalar_fold) == 0) {
                return 0;
            }
        }
    }

    if (finalize_result(current, scalar_iterations, scalar_samples,
                        scalar_fold, &scalar_result) == 0 ||
        finalize_result(current, neon_iterations, neon_samples,
                        neon_fold, &neon_result) == 0) {
        return 0;
    }

    print_result(MODE_SCALAR_BATCH4, current, &scalar_result);
    print_result(MODE_NEON_BATCH4, current, &neon_result);
    speedup_mib = neon_result.median_mib_per_second /
                  scalar_result.median_mib_per_second;
    speedup_ns = scalar_result.median_ns_per_byte /
                 neon_result.median_ns_per_byte;
    relative_difference = speedup_mib > speedup_ns
                        ? (speedup_mib - speedup_ns) / speedup_mib
                        : (speedup_ns - speedup_mib) / speedup_ns;
    if (relative_difference > 0.000001) {
        fprintf(stderr, "speedup cross-check failed for %zu bytes\n",
                current->message_bytes);
        return 0;
    }

    printf("SPEEDUP message_bytes=%zu scalar_mib_per_s=%.6f "
           "neon_mib_per_s=%.6f scalar_ns_per_byte=%.6f "
           "neon_ns_per_byte=%.6f speedup=%.6f "
           "ns_crosscheck=%.6f\n",
           current->message_bytes, scalar_result.median_mib_per_second,
           neon_result.median_mib_per_second,
           scalar_result.median_ns_per_byte,
           neon_result.median_ns_per_byte, speedup_mib, speedup_ns);
    printf("SPEEDUP_CSV,%zu,%.6f,%.6f,%.6f,%.6f,%.6f\n",
           current->message_bytes, scalar_result.median_mib_per_second,
           neon_result.median_mib_per_second,
           scalar_result.median_ns_per_byte,
           neon_result.median_ns_per_byte, speedup_mib);
    return 1;
}

int main(void)
{
    static const size_t message_sizes[] = {
        64u, 1024u, 16384u, 1048576u
    };
    benchmark_case cases[sizeof(message_sizes) / sizeof(message_sizes[0])] = {
        {0}
    };
    uint64_t overall_checksum = UINT64_C(1469598103934665603);
    size_t i;
    int passed = 1;

    if (neon_is_supported() == 0) {
        fputs("SKIP: Linux AArch64 ASIMD support is unavailable\n", stderr);
        return 77;
    }

    printf("SM3 paired scalar-batch4 and NEON-batch4 benchmark\n");
    printf("clock=CLOCK_MONOTONIC_RAW samples=%u target_sample_seconds=%.3f\n",
           BENCH_SAMPLE_COUNT, TARGET_SAMPLE_SECONDS);
    printf("NOTE: each iteration processes four equal-length messages; "
           "speedup compares scalar-batch4 with neon-batch4.\n");

    for (i = 0u; i < sizeof(message_sizes) / sizeof(message_sizes[0]); ++i) {
        if (prepare_case(&cases[i], message_sizes[i]) == 0) {
            passed = 0;
            break;
        }
    }
    if (passed != 0) {
        puts("PASS: all NEON digests match scalar references before timing");
        for (i = 0u;
             i < sizeof(message_sizes) / sizeof(message_sizes[0]); ++i) {
            if (run_case(&cases[i]) == 0) {
                passed = 0;
                break;
            }
            overall_checksum = fold_bytes(
                overall_checksum, (const uint8_t *)&cases[i].checksum,
                sizeof(cases[i].checksum));
        }
    }

    for (i = 0u; i < sizeof(message_sizes) / sizeof(message_sizes[0]); ++i) {
        free(cases[i].storage);
    }

    if (passed == 0) {
        puts("FAIL: paired NEON benchmark did not complete");
        return EXIT_FAILURE;
    }

    printf("\nPASS: all paired benchmark cases completed "
           "overall_checksum=%016" PRIx64 "\n", overall_checksum);
    return EXIT_SUCCESS;
}
