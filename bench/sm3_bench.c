#define _POSIX_C_SOURCE 200809L

#include "sm3.h"

#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define BENCH_SAMPLE_COUNT 7u
#define BENCH_BATCH_WIDTH 8u
#define TARGET_SAMPLE_SECONDS 0.12
#define MIN_CALIBRATION_SECONDS 0.01

static clockid_t benchmark_clock(void)
{
#ifdef CLOCK_MONOTONIC_RAW
    return CLOCK_MONOTONIC_RAW;
#else
    return CLOCK_MONOTONIC;
#endif
}

static const char *benchmark_clock_name(void)
{
#ifdef CLOCK_MONOTONIC_RAW
    return "CLOCK_MONOTONIC_RAW";
#else
    return "CLOCK_MONOTONIC";
#endif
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

static int calculate_output_size(size_t iterations, size_t lanes,
                                 size_t *call_count, size_t *output_bytes)
{
    if (iterations > SIZE_MAX / lanes) {
        return 0;
    }
    *call_count = iterations * lanes;
    if (*call_count > SIZE_MAX / SM3_DIGEST_SIZE) {
        return 0;
    }
    *output_bytes = *call_count * SM3_DIGEST_SIZE;
    return 1;
}

static int hash_workload(const uint8_t *messages, size_t message_bytes,
                         size_t lanes, size_t iterations, uint8_t *outputs,
                         double *seconds)
{
    struct timespec start;
    struct timespec end;
    const clockid_t clock_id = benchmark_clock();
    size_t iteration;
    size_t lane;

    if (clock_gettime(clock_id, &start) != 0) {
        perror("clock_gettime start");
        return 0;
    }
    for (iteration = 0u; iteration < iterations; ++iteration) {
        for (lane = 0u; lane < lanes; ++lane) {
            const size_t output_index = (iteration * lanes) + lane;

            sm3_hash(messages + (lane * message_bytes), message_bytes,
                     outputs + (output_index * SM3_DIGEST_SIZE));
        }
    }
    if (clock_gettime(clock_id, &end) != 0) {
        perror("clock_gettime end");
        return 0;
    }

    *seconds = elapsed_seconds(&start, &end);
    return 1;
}

static int validate_outputs(const uint8_t *outputs, size_t call_count,
                            size_t lanes, const uint8_t *references)
{
    size_t call;

    for (call = 0u; call < call_count; ++call) {
        const size_t lane = call % lanes;

        if (memcmp(outputs + (call * SM3_DIGEST_SIZE),
                   references + (lane * SM3_DIGEST_SIZE),
                   SM3_DIGEST_SIZE) != 0) {
            fprintf(stderr, "digest validation failed at call %zu\n", call);
            return 0;
        }
    }
    return 1;
}

static int calibrate_iterations(const uint8_t *messages, size_t message_bytes,
                                size_t lanes, const uint8_t *references,
                                size_t *result_iterations,
                                uint64_t *calibration_checksum)
{
    uint8_t *outputs = NULL;
    size_t iterations = 1u;
    double seconds = 0.0;

    *calibration_checksum = UINT64_C(1469598103934665603);
    for (;;) {
        size_t call_count;
        size_t output_bytes;
        uint8_t *resized_outputs;

        if (!calculate_output_size(iterations, lanes, &call_count,
                                   &output_bytes)) {
            fprintf(stderr, "calibration output size overflow\n");
            free(outputs);
            return 0;
        }
        resized_outputs = (uint8_t *)realloc(outputs, output_bytes);
        if (resized_outputs == NULL) {
            fprintf(stderr, "unable to allocate %zu calibration bytes\n",
                    output_bytes);
            free(outputs);
            return 0;
        }
        outputs = resized_outputs;

        if (!hash_workload(messages, message_bytes, lanes, iterations,
                           outputs, &seconds) ||
            !validate_outputs(outputs, call_count, lanes, references)) {
            free(outputs);
            return 0;
        }
        *calibration_checksum = fold_bytes(*calibration_checksum, outputs,
                                           output_bytes);

        if (seconds >= MIN_CALIBRATION_SECONDS) {
            break;
        }
        if (iterations > (SIZE_MAX / 2u)) {
            fprintf(stderr, "calibration iteration overflow\n");
            free(outputs);
            return 0;
        }
        iterations *= 2u;
    }

    if (seconds < TARGET_SAMPLE_SECONDS) {
        const double estimate =
            ((double)iterations * TARGET_SAMPLE_SECONDS) / seconds;
        const size_t maximum_iterations =
            SIZE_MAX / lanes / SM3_DIGEST_SIZE;
        size_t estimated_iterations;

        if (estimate > (double)maximum_iterations) {
            fprintf(stderr, "estimated iteration count is too large\n");
            free(outputs);
            return 0;
        }
        estimated_iterations = (size_t)estimate;
        if ((double)estimated_iterations < estimate) {
            ++estimated_iterations;
        }
        if (estimated_iterations <= iterations) {
            estimated_iterations = iterations + 1u;
        }
        iterations = estimated_iterations;
    }

    free(outputs);
    *result_iterations = iterations;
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
    const size_t middle = BENCH_SAMPLE_COUNT / 2u;

    if ((BENCH_SAMPLE_COUNT % 2u) == 0u) {
        return (samples[middle - 1u] + samples[middle]) / 2.0;
    }
    return samples[middle];
}

static int run_case(const char *mode, size_t message_bytes, size_t lanes,
                    uint64_t *case_checksum)
{
    uint8_t *messages;
    uint8_t references[BENCH_BATCH_WIDTH * SM3_DIGEST_SIZE];
    uint8_t *outputs;
    double samples[BENCH_SAMPLE_COUNT];
    double sorted_samples[BENCH_SAMPLE_COUNT];
    uint64_t warmup_checksum = UINT64_C(1469598103934665603);
    uint64_t calibration_checksum;
    uint64_t measured_checksum = UINT64_C(1469598103934665603);
    uint64_t bytes_per_sample;
    size_t iterations;
    size_t call_count;
    size_t output_bytes;
    size_t lane;
    size_t sample;
    double median_seconds;
    double min_seconds;
    double median_mib_per_second;
    double median_ns_per_byte;

    if (message_bytes > SIZE_MAX / lanes) {
        fprintf(stderr, "message allocation size overflow\n");
        return 0;
    }
    messages = (uint8_t *)malloc(message_bytes * lanes);
    if (messages == NULL) {
        fprintf(stderr, "unable to allocate %zu message bytes\n",
                message_bytes * lanes);
        return 0;
    }

    for (lane = 0u; lane < lanes; ++lane) {
        fill_message(messages + (lane * message_bytes), message_bytes, lane);
        sm3_hash(messages + (lane * message_bytes), message_bytes,
                 references + (lane * SM3_DIGEST_SIZE));
    }
    warmup_checksum = fold_bytes(warmup_checksum, references,
                                 lanes * SM3_DIGEST_SIZE);

    if (!calibrate_iterations(messages, message_bytes, lanes, references,
                              &iterations, &calibration_checksum) ||
        !calculate_output_size(iterations, lanes, &call_count,
                               &output_bytes)) {
        free(messages);
        return 0;
    }

    outputs = (uint8_t *)malloc(output_bytes);
    if (outputs == NULL) {
        fprintf(stderr, "unable to allocate %zu measured output bytes\n",
                output_bytes);
        free(messages);
        return 0;
    }

    bytes_per_sample = (uint64_t)iterations * (uint64_t)message_bytes *
                       (uint64_t)lanes;
    printf("\nCASE_BEGIN mode=%s message_bytes=%zu lanes=%zu\n",
           mode, message_bytes, lanes);
    printf("WARMUP mode=%s message_bytes=%zu checksum=%016" PRIx64 "\n",
           mode, message_bytes, warmup_checksum);
    printf("CALIBRATION mode=%s message_bytes=%zu checksum=%016" PRIx64
           "\n", mode, message_bytes, calibration_checksum);

    for (sample = 0u; sample < BENCH_SAMPLE_COUNT; ++sample) {
        if (!hash_workload(messages, message_bytes, lanes, iterations,
                           outputs, &samples[sample]) ||
            !validate_outputs(outputs, call_count, lanes, references)) {
            free(outputs);
            free(messages);
            return 0;
        }
        measured_checksum = fold_bytes(measured_checksum, outputs,
                                       output_bytes);
        printf("SAMPLE mode=%s message_bytes=%zu sample=%zu "
               "iterations=%zu total_bytes=%" PRIu64 " seconds=%.9f\n",
               mode, message_bytes, sample + 1u, iterations,
               bytes_per_sample, samples[sample]);
    }

    memcpy(sorted_samples, samples, sizeof(samples));
    sort_samples(sorted_samples);
    median_seconds = median_sample(sorted_samples);
    min_seconds = sorted_samples[0];
    median_mib_per_second =
        ((double)bytes_per_sample / (1024.0 * 1024.0)) / median_seconds;
    median_ns_per_byte =
        (median_seconds * 1000000000.0) / (double)bytes_per_sample;

    printf("RESULT mode=%s message_bytes=%zu iterations=%zu "
           "total_bytes=%" PRIu64 " samples=%u median_seconds=%.9f "
           "min_seconds=%.9f median_mib_per_s=%.3f "
           "median_ns_per_byte=%.3f checksum=%016" PRIx64
           " measured_fold=%016" PRIx64 "\n",
           mode, message_bytes, iterations, bytes_per_sample,
           BENCH_SAMPLE_COUNT, median_seconds, min_seconds,
           median_mib_per_second, median_ns_per_byte, warmup_checksum,
           measured_checksum);
    printf("CSV,%s,%zu,%zu,%u,%.9f,%.9f,%.3f,%.3f,%016" PRIx64 "\n",
           mode, message_bytes, iterations, BENCH_SAMPLE_COUNT,
           median_seconds, min_seconds, median_mib_per_second,
           median_ns_per_byte, warmup_checksum);

    free(outputs);
    free(messages);
    *case_checksum = warmup_checksum;
    return 1;
}

int main(void)
{
    static const size_t single_sizes[] = {
        64u, 1024u, 16384u, 1048576u, 16777216u
    };
    static const size_t batch_sizes[] = {
        64u, 1024u, 16384u, 1048576u
    };
    uint64_t overall_checksum = UINT64_C(1469598103934665603);
    size_t i;

    printf("SM3 generic C benchmark\n");
    printf("clock=%s samples=%u target_sample_seconds=%.3f\n",
           benchmark_clock_name(), BENCH_SAMPLE_COUNT,
           TARGET_SAMPLE_SECONDS);
    printf("NOTE: scalar-batch8 performs 8 sm3_hash calls sequentially "
           "per iteration; it is not SIMD or parallel.\n");

    for (i = 0u; i < sizeof(single_sizes) / sizeof(single_sizes[0]); ++i) {
        uint64_t case_checksum;

        if (!run_case("single", single_sizes[i], 1u, &case_checksum)) {
            return 1;
        }
        overall_checksum = fold_bytes(overall_checksum,
                                      (const uint8_t *)&case_checksum,
                                      sizeof(case_checksum));
    }
    for (i = 0u; i < sizeof(batch_sizes) / sizeof(batch_sizes[0]); ++i) {
        uint64_t case_checksum;

        if (!run_case("scalar-batch8", batch_sizes[i], BENCH_BATCH_WIDTH,
                      &case_checksum)) {
            return 1;
        }
        overall_checksum = fold_bytes(overall_checksum,
                                      (const uint8_t *)&case_checksum,
                                      sizeof(case_checksum));
    }

    printf("\nPASS: all generic benchmark cases completed "
           "overall_checksum=%016" PRIx64 "\n", overall_checksum);
    return 0;
}
