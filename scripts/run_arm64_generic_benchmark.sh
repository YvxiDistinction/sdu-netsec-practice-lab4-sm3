#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

required_files=(
    "${project_root}/Makefile"
    "${project_root}/include/sm3.h"
    "${project_root}/src/common/sm3.c"
    "${project_root}/test/sm3_test.c"
    "${project_root}/bench/sm3_bench.c"
)
if [[ ! -d "${project_root}/.git" ]]; then
    printf 'ERROR: unable to locate the SM3 project root from %s\n' \
        "${script_dir}" >&2
    exit 1
fi
for required_file in "${required_files[@]}"; do
    if [[ ! -f "${required_file}" ]]; then
        printf 'ERROR: required file is missing: %s\n' "${required_file}" >&2
        exit 1
    fi
done

architecture="$(uname -m)"
if [[ "${architecture}" != "aarch64" ]]; then
    printf 'ERROR: ARM64 generic benchmark requires aarch64; detected %s, not aarch64.\n' \
        "${architecture}" >&2
    exit 1
fi

requested_cpu="${SM3_BENCH_CPU:-0}"
if [[ ! "${requested_cpu}" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: SM3_BENCH_CPU must be a non-negative integer.\n' >&2
    exit 2
fi

if awk '
    /^[[:space:]]*Features[[:space:]]*:/ {
        for (i = 2; i <= NF; ++i) {
            if ($i == "asimd") {
                found = 1
            }
        }
    }
    END { exit(found ? 0 : 1) }
' /proc/cpuinfo; then
    asimd_available="yes"
else
    asimd_available="no"
fi

lscpu_output="$(LC_ALL=C lscpu 2>&1 || true)"
lscpu_extended="$(LC_ALL=C lscpu -e 2>&1 || true)"
lscpu_online="$(LC_ALL=C lscpu -e=CPU,ONLINE 2>&1 || true)"
cpu_model="$(
    printf '%s\n' "${lscpu_output}" |
        awk -F: '/^Model name:/ && !found {
            sub(/^[[:space:]]+/, "", $2)
            print $2
            found = 1
        }'
)"
cpu_count="$(
    printf '%s\n' "${lscpu_output}" |
        awk -F: '/^CPU\(s\):/ && !found {
            sub(/^[[:space:]]+/, "", $2)
            print $2
            found = 1
        }'
)"

if printf '%s\n' "${lscpu_online}" |
   awk -v cpu="${requested_cpu}" '
       NR > 1 && $1 == cpu && tolower($2) == "yes" { found = 1 }
       END { exit(found ? 0 : 1) }
   '; then
    cpu_online="yes"
else
    cpu_online="no"
fi

if command -v taskset >/dev/null 2>&1; then
    taskset_available="yes"
else
    taskset_available="no"
fi
if [[ "${taskset_available}" == "yes" && "${cpu_online}" == "yes" ]] &&
   taskset -c "${requested_cpu}" true >/dev/null 2>&1; then
    taskset_binding="yes"
    binding_status=0
else
    taskset_binding="no"
    binding_status=1
fi

if command -v gcc >/dev/null 2>&1; then
    gcc_output="$(gcc --version 2>&1 || true)"
    gcc_version="${gcc_output%%$'\n'*}"
    gcc_machine="$(gcc -dumpmachine 2>&1 || true)"
else
    gcc_version="not installed"
    gcc_machine="unavailable"
fi
if command -v make >/dev/null 2>&1; then
    make_output="$(make --version 2>&1 || true)"
    make_version="${make_output%%$'\n'*}"
else
    make_version="not installed"
fi

git_commit="$(git -C "${project_root}" rev-parse HEAD)"
git_status="$(git -C "${project_root}" status --short)"
record_local_time="$(date --iso-8601=seconds)"
record_utc_time="$(date --utc --iso-8601=seconds)"
uname_all="$(uname -a)"

results_dir_setting="${SM3_RESULTS_DIR:-results/arm64}"
if [[ "${results_dir_setting}" == /* ]]; then
    output_dir="${results_dir_setting}"
else
    output_dir="${project_root}/${results_dir_setting}"
fi
text_output="${output_dir}/generic_benchmark.txt"
csv_output="${output_dir}/generic_benchmark.csv"
benchmark_binary="${project_root}/build/generic/sm3_bench"

mkdir -p -- "${output_dir}"
text_tmp="$(mktemp "${output_dir}/.generic_benchmark.XXXXXX")"
csv_tmp="$(mktemp "${output_dir}/.generic_benchmark_csv.XXXXXX")"
raw_tmp="$(mktemp "${output_dir}/.generic_benchmark_raw.XXXXXX")"
disassembly_tmp="$(mktemp "${output_dir}/.generic_benchmark_objdump.XXXXXX")"
trap 'rm -f -- "${text_tmp}" "${csv_tmp}" "${raw_tmp}" "${disassembly_tmp}"' EXIT

cd "${project_root}"
benchmark_build_plan="$(make -n -B bench-generic 2>&1 || true)"
if grep -Eiq -- '(^|[[:space:]])(-mavx[^[:space:]]*|-march=[^[:space:]]*|-mtune=[^[:space:]]*|-mfpu=[^[:space:]]*|-mcpu=[^[:space:]]*|-pthread)' \
    <<<"${benchmark_build_plan}"; then
    arm_specific_flags="yes"
else
    arm_specific_flags="no"
fi
if grep -Eiq 'arm_neon\.h|\b(vld1|vst1|vadd|vsub|veor|vand|vorr|vshl|vshr|vext|vdup|vreinterpret)[a-z0-9_]*\b' \
    src/common/sm3.c bench/sm3_bench.c; then
    explicit_neon_intrinsics="yes"
else
    explicit_neon_intrinsics="no"
fi

set +e
(
    overall_status=0
    last_status=0

    run_step() {
        local label="$1"
        shift

        printf '\n[%s]\n' "${label}"
        printf 'Command:'
        printf ' %q' "$@"
        printf '\n'
        if "$@"; then
            last_status=0
            printf 'Step result: PASS\n'
        else
            last_status=$?
            overall_status=1
            printf 'Step result: FAIL (exit status %d)\n' "${last_status}"
        fi
    }

    printf 'SM3 ARM64 Generic C Benchmark Record\n'
    printf '===================================\n'

    printf '\n[Environment]\n'
    printf 'Local time: %s\n' "${record_local_time}"
    printf 'UTC time: %s\n' "${record_utc_time}"
    printf 'uname -a: %s\n' "${uname_all}"
    printf 'uname -m: %s\n' "${architecture}"
    printf 'Execution user: %s\n' "$(id -un)"
    printf 'CPU model: %s\n' "${cpu_model:-unavailable}"
    printf 'Logical CPU count: %s\n' "${cpu_count:-unavailable}"
    printf 'asimd available: %s\n' "${asimd_available}"
    printf 'GCC: %s\n' "${gcc_version}"
    printf 'gcc -dumpmachine: %s\n' "${gcc_machine}"
    printf 'Make: %s\n' "${make_version}"
    printf 'Git commit: %s\n' "${git_commit}"
    printf '%s\n' 'Git status --short:'
    if [[ -n "${git_status}" ]]; then
        printf '%s\n' "${git_status}"
    else
        printf '(clean)\n'
    fi

    printf '\n[CPU Topology]\n'
    printf '%s\n' "${lscpu_output}"
    printf '\n[lscpu -e]\n'
    printf '%s\n' "${lscpu_extended}"

    printf '\n[CPU Affinity]\n'
    printf 'taskset available: %s\n' "${taskset_available}"
    printf 'requested logical CPU: %s\n' "${requested_cpu}"
    printf 'requested CPU online: %s\n' "${cpu_online}"
    printf 'taskset binding check: %s\n' "${taskset_binding}"
    if (( binding_status == 0 )); then
        printf 'actual benchmark CPU: %s\n' "${requested_cpu}"
        printf 'Step result: PASS\n'
    else
        printf 'actual benchmark CPU: unavailable\n'
        printf 'Step result: FAIL\n'
        overall_status=1
    fi

    printf '\n[Baseline Scope]\n'
    if [[ "${explicit_neon_intrinsics}" == "no" ]]; then
        printf 'no explicit NEON intrinsics are used in the generic source: yes\n'
    else
        printf 'no explicit NEON intrinsics are used in the generic source: no\n'
    fi
    if [[ "${arm_specific_flags}" == "no" ]]; then
        printf 'no ARM-specific compile flags were enabled: yes\n'
    else
        printf 'no ARM-specific compile flags were enabled: no\n'
    fi
    if [[ "${explicit_neon_intrinsics}" == "no" &&
          "${arm_specific_flags}" == "no" ]]; then
        printf 'this result is the generic C baseline: yes\n'
    else
        printf 'this result is the generic C baseline: no\n'
    fi
    printf '%s\n' 'scalar-batch8 is sequential scalar throughput, not the future NEON four-way paired baseline.'
    printf '%s\n' 'future scalar-batch4 and neon-batch4 measurements must use the same logical CPU.'

    run_step 'Generic correctness prerequisite' make test-generic
    correctness_status=${last_status}
    run_step 'Generic benchmark compilation' make -B bench-generic
    compilation_status=${last_status}

    printf '\n[Compile Flag Validation]\n'
    printf 'Explicit NEON intrinsics in generic source: %s\n' \
        "${explicit_neon_intrinsics}"
    printf 'Forbidden ARM/native/SIMD flags in generic build plan: %s\n' \
        "${arm_specific_flags}"
    if [[ "${explicit_neon_intrinsics}" == "no" &&
          "${arm_specific_flags}" == "no" ]]; then
        compile_flag_status=0
        printf 'Step result: PASS\n'
    else
        compile_flag_status=1
        overall_status=1
        printf 'Step result: FAIL\n'
    fi

    printf '\n[Binary Instruction Inspection]\n'
    printf 'Command: objdump -d %q\n' "${benchmark_binary}"
    objdump_status=0
    ymm_detected="unavailable"
    zmm_detected="unavailable"
    avx2_detected="unavailable"
    arm_vector_registers="unavailable"
    arm_vector_instructions="unavailable"
    if (( compilation_status != 0 )); then
        printf 'objdump skipped because benchmark compilation failed.\n'
        objdump_status=1
        overall_status=1
    elif ! command -v objdump >/dev/null 2>&1; then
        printf 'objdump is not installed or not in PATH.\n'
        objdump_status=1
        overall_status=1
    elif objdump -d "${benchmark_binary}" >"${disassembly_tmp}"; then
        if grep -Eiq '\b%?ymm[0-9]+\b' "${disassembly_tmp}"; then
            ymm_detected="yes"
        else
            ymm_detected="no"
        fi
        if grep -Eiq '\b%?zmm[0-9]+\b' "${disassembly_tmp}"; then
            zmm_detected="yes"
        else
            zmm_detected="no"
        fi
        if grep -Eiq '[[:space:]](vpadd[bwdq]|vpsub[bwdq]|vpmull?d|vpmuludq|vpxor|vpsll[dq]|vpsrl[dq]|vpshufb|vperm[a-z0-9]*|vpgather[a-z0-9]*|vpbroadcast[bwdq])[[:space:]]' \
            "${disassembly_tmp}"; then
            avx2_detected="yes"
        else
            avx2_detected="no"
        fi
        if grep -Eiq '\b(v[0-9]+\.[0-9]+[bhsd]|q[0-9]+)\b' \
            "${disassembly_tmp}"; then
            arm_vector_registers="yes"
        else
            arm_vector_registers="no"
        fi
        if grep -Eiq '[[:space:]](add|sub|mul|and|orr|eor|shl|sshr|ushr|ext|tbl|movi|dup|ldr|str|ld1|st1)[[:space:]].*\b(v[0-9]+\.[0-9]+[bhsd]|q[0-9]+)\b' \
            "${disassembly_tmp}"; then
            arm_vector_instructions="yes"
        else
            arm_vector_instructions="no"
        fi
        printf 'YMM detected: %s\n' "${ymm_detected}"
        printf 'ZMM detected: %s\n' "${zmm_detected}"
        printf 'explicit AVX2 detected: %s\n' "${avx2_detected}"
        printf 'ARM NEON/ASIMD vector registers detected: %s\n' \
            "${arm_vector_registers}"
        printf 'ARM NEON/ASIMD vector instructions detected: %s\n' \
            "${arm_vector_instructions}"
        if [[ "${ymm_detected}" == "no" && "${zmm_detected}" == "no" &&
              "${avx2_detected}" == "no" ]]; then
            printf 'Step result: PASS\n'
        else
            objdump_status=1
            overall_status=1
            printf 'Step result: FAIL\n'
        fi
    else
        objdump_status=$?
        overall_status=1
        printf 'objdump failed with exit status %d\n' "${objdump_status}"
        printf 'Step result: FAIL\n'
    fi

    printf '\n[Generic Benchmark Execution]\n'
    printf 'Command: taskset -c %q %q\n' \
        "${requested_cpu}" "${benchmark_binary}"
    if (( binding_status == 0 && correctness_status == 0 &&
          compilation_status == 0 && compile_flag_status == 0 &&
          objdump_status == 0 )); then
        taskset -c "${requested_cpu}" "${benchmark_binary}" 2>&1 |
            tee "${raw_tmp}"
        benchmark_pipeline=("${PIPESTATUS[@]}")
        if (( benchmark_pipeline[0] == 0 && benchmark_pipeline[1] == 0 )); then
            benchmark_status=0
            printf 'Step result: PASS\n'
        else
            benchmark_status=1
            overall_status=1
            printf 'Step result: FAIL (benchmark=%d, tee=%d)\n' \
                "${benchmark_pipeline[0]}" "${benchmark_pipeline[1]}"
        fi
    else
        benchmark_status=1
        overall_status=1
        printf 'Benchmark skipped because a required prerequisite failed.\n'
        printf 'Step result: FAIL\n'
    fi

    printf '\n[CSV Generation and Validation]\n'
    {
        printf '%s\n' 'mode,message_bytes,iterations,samples,median_seconds,min_seconds,median_mib_per_s,median_ns_per_byte,checksum'
        awk -F, '/^CSV,/{sub(/^CSV,/, ""); print}' "${raw_tmp}"
    } >"${csv_tmp}"
    csv_rows="$(awk 'END { print NR }' "${csv_tmp}")"
    if (( benchmark_status == 0 )) &&
       awk -F, '
           BEGIN {
               header = "mode,message_bytes,iterations,samples,median_seconds,min_seconds,median_mib_per_s,median_ns_per_byte,checksum"
               expected["single" SUBSEP "64"] = 1
               expected["single" SUBSEP "1024"] = 1
               expected["single" SUBSEP "16384"] = 1
               expected["single" SUBSEP "1048576"] = 1
               expected["single" SUBSEP "16777216"] = 1
               expected["scalar-batch8" SUBSEP "64"] = 1
               expected["scalar-batch8" SUBSEP "1024"] = 1
               expected["scalar-batch8" SUBSEP "16384"] = 1
               expected["scalar-batch8" SUBSEP "1048576"] = 1
           }
           NR == 1 {
               if ($0 != header || NF != 9) bad = 1
               next
           }
           {
               if (NF != 9) bad = 1
               for (i = 1; i <= 9; ++i) {
                   if ($i == "" || tolower($i) ~ /(nan|inf)/) bad = 1
               }
               if ($3 !~ /^[0-9]+$/ || ($3 + 0) <= 0) bad = 1
               if ($4 != "7") bad = 1
               for (i = 5; i <= 8; ++i) {
                   if ($i !~ /^[0-9]+([.][0-9]+)?$/ || ($i + 0) <= 0) bad = 1
               }
               if ($9 !~ /^[0-9a-fA-F]+$/ || length($9) != 16) bad = 1
               key = $1 SUBSEP $2
               if (!(key in expected) || ++seen[key] != 1) bad = 1
           }
           END {
               if (NR != 10) bad = 1
               for (key in expected) {
                   if (seen[key] != 1) bad = 1
               }
               exit bad
           }
       ' "${csv_tmp}"; then
        csv_status=0
        printf 'CSV rows including header: %s\n' "${csv_rows}"
        printf 'CSV fields per row: 9\n'
        printf 'CSV expected mode/length combinations: complete and unique\n'
        printf 'CSV numeric and checksum validation: PASS\n'
        printf 'Step result: PASS\n'
    else
        csv_status=1
        overall_status=1
        printf 'CSV rows including header: %s\n' "${csv_rows}"
        printf 'CSV validation: FAIL\n'
        printf 'Step result: FAIL\n'
    fi

    printf '\n[Step Exit Status]\n'
    printf 'CPU binding exit status: %d\n' "${binding_status}"
    printf 'Correctness test exit status: %d\n' "${correctness_status}"
    printf 'Benchmark compilation exit status: %d\n' "${compilation_status}"
    printf 'Compile flag validation exit status: %d\n' \
        "${compile_flag_status}"
    printf 'Instruction inspection exit status: %d\n' "${objdump_status}"
    printf 'Benchmark exit status: %d\n' "${benchmark_status}"
    printf 'CSV validation exit status: %d\n' "${csv_status}"

    printf '\n[Overall Conclusion]\n'
    if (( binding_status == 0 && correctness_status == 0 &&
          compilation_status == 0 && compile_flag_status == 0 &&
          objdump_status == 0 && benchmark_status == 0 && csv_status == 0 )); then
        printf 'PASS: ARM64 generic C benchmark and CSV validation completed successfully.\n'
    else
        printf 'FAIL: binding=%d correctness=%d compilation=%d flags=%d '
        printf 'objdump=%d benchmark=%d csv=%d.\n' \
            "${binding_status}" "${correctness_status}" \
            "${compilation_status}" "${compile_flag_status}" \
            "${objdump_status}" "${benchmark_status}" "${csv_status}"
    fi

    exit "${overall_status}"
) 2>&1 | tee "${text_tmp}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if (( pipeline_status[1] != 0 )); then
    printf 'ERROR: unable to write ARM64 benchmark record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 "${text_tmp}"
mv -f -- "${text_tmp}" "${text_output}"
if [[ -f "${csv_tmp}" ]] &&
   grep -Fqx 'CSV validation exit status: 0' "${text_output}"; then
    chmod 0644 "${csv_tmp}"
    mv -f -- "${csv_tmp}" "${csv_output}"
    printf 'Saved ARM64 benchmark CSV to %s\n' "${csv_output}"
else
    rm -f -- "${csv_tmp}"
    printf 'ARM64 benchmark CSV was not installed because validation failed.\n'
fi
rm -f -- "${raw_tmp}" "${disassembly_tmp}"
trap - EXIT
printf 'Saved ARM64 benchmark record to %s\n' "${text_output}"
exit "${pipeline_status[0]}"
