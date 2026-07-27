#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
output_dir="${project_root}/results/x86"
text_output="${output_dir}/generic_benchmark.txt"
csv_output="${output_dir}/generic_benchmark.csv"
benchmark_binary="${project_root}/build/generic/sm3_bench"
requested_cpu="${SM3_BENCH_CPU:-0}"

required_files=(
    "${project_root}/Makefile"
    "${project_root}/include/sm3.h"
    "${project_root}/src/common/sm3.c"
    "${project_root}/test/sm3_test.c"
    "${project_root}/bench/sm3_bench.c"
)
for required_file in "${required_files[@]}"; do
    if [[ ! -f "${required_file}" ]]; then
        printf 'Required file is missing: %s\n' "${required_file}" >&2
        exit 1
    fi
done
if [[ ! "${requested_cpu}" =~ ^[0-9]+$ ]]; then
    printf 'SM3_BENCH_CPU must be a non-negative CPU number: %s\n' \
        "${requested_cpu}" >&2
    exit 1
fi

cd "${project_root}"
mkdir -p "${output_dir}"

record_time="$(date --iso-8601=seconds)"
uname_all="$(uname -a)"
machine_arch="$(uname -m)"
cpu_model="$(LC_ALL=C lscpu | awk -F: '/^Model name:/{sub(/^[[:space:]]+/, "", $2); print $2; exit}')"
cpu_topology="$(LC_ALL=C lscpu -e=CPU,CORE,SOCKET,ONLINE,MAXMHZ,MINMHZ 2>&1 || true)"
gcc_version="$(gcc --version | sed -n '1p')"
git_commit="$(git -c "safe.directory=${project_root}" rev-parse HEAD)"
git_status="$(git -c "safe.directory=${project_root}" status --short)"

text_tmp="$(mktemp "${output_dir}/.generic_benchmark.XXXXXX")"
csv_tmp="$(mktemp "${output_dir}/.generic_benchmark_csv.XXXXXX")"
raw_tmp="$(mktemp "${output_dir}/.generic_benchmark_raw.XXXXXX")"
disassembly_tmp="$(mktemp "${output_dir}/.generic_benchmark_objdump.XXXXXX")"
trap 'rm -f -- "${text_tmp}" "${csv_tmp}" "${raw_tmp}" "${disassembly_tmp}"' EXIT

benchmark_command=("${benchmark_binary}")
taskset_available=no
taskset_used=no
actual_cpu=unbound
taskset_note='taskset is not available; benchmark will run without CPU affinity.'
if command -v taskset >/dev/null 2>&1; then
    taskset_available=yes
    if taskset -c "${requested_cpu}" true >/dev/null 2>&1; then
        taskset_used=yes
        actual_cpu="${requested_cpu}"
        taskset_note="taskset binding enabled for logical CPU ${requested_cpu}."
        benchmark_command=(taskset -c "${requested_cpu}" "${benchmark_binary}")
    else
        taskset_note="taskset is available, but logical CPU ${requested_cpu} cannot be selected; benchmark will run unpinned."
    fi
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

    printf 'Generic C SM3 Benchmark Record\n'
    printf '==============================\n'
    printf '\n[Environment]\n'
    printf 'Time: %s\n' "${record_time}"
    printf 'uname -a: %s\n' "${uname_all}"
    printf 'uname -m: %s\n' "${machine_arch}"
    printf 'CPU model: %s\n' "${cpu_model:-unavailable}"
    printf 'GCC: %s\n' "${gcc_version}"
    printf 'Git commit: %s\n' "${git_commit}"
    printf '%s\n' 'Git status --short:'
    if [[ -n "${git_status}" ]]; then
        printf '%s\n' "${git_status}"
    else
        printf '%s\n' '(clean)'
    fi
    printf 'taskset available: %s\n' "${taskset_available}"
    printf 'taskset used: %s\n' "${taskset_used}"
    printf 'requested CPU: %s\n' "${requested_cpu}"
    printf 'actual benchmark CPU: %s\n' "${actual_cpu}"
    printf 'taskset note: %s\n' "${taskset_note}"
    printf '%s\n' 'Scope note: results are for comparisons on this machine under similar conditions.'
    printf '%s\n' 'Scope note: do not use these absolute results to compare x86 with Kunpeng.'
    printf '%s\n' 'Scope note: generic and future AVX2 runs must use the same logical CPU.'
    printf '%s\n' 'Scope note: WSL topology data may not reliably distinguish P-cores from E-cores.'
    printf '\n[Logical CPU topology]\n'
    printf '%s\n' 'Command: lscpu -e=CPU,CORE,SOCKET,ONLINE,MAXMHZ,MINMHZ'
    if [[ -n "${cpu_topology}" ]]; then
        printf '%s\n' "${cpu_topology}"
    else
        printf '%s\n' 'Topology fields unavailable.'
    fi

    run_step 'Generic correctness prerequisite' make test-generic
    correctness_status=${last_status}

    run_step 'Generic benchmark compilation' make -B bench-generic
    compilation_status=${last_status}

    printf '\n[Binary instruction inspection]\n'
    printf 'Command: objdump -d -M intel %q\n' "${benchmark_binary}"
    objdump_status=0
    avx2_detected=unavailable
    ymm_detected=unavailable
    zmm_detected=unavailable
    if (( compilation_status != 0 )); then
        printf '%s\n' 'objdump skipped because benchmark compilation failed.'
        objdump_status=1
        overall_status=1
    elif ! command -v objdump >/dev/null 2>&1; then
        printf '%s\n' 'objdump is not installed or not in PATH.'
        objdump_status=1
        overall_status=1
    elif objdump -d -M intel "${benchmark_binary}" >"${disassembly_tmp}"; then
        if grep -Eiq '\b%?ymm[0-9]+\b' "${disassembly_tmp}"; then
            ymm_detected=yes
        else
            ymm_detected=no
        fi
        if grep -Eiq '\b%?zmm[0-9]+\b' "${disassembly_tmp}"; then
            zmm_detected=yes
        else
            zmm_detected=no
        fi
        if grep -Eiq '[[:space:]](vpadd[bwdq]|vpsub[bwdq]|vpmull?d|vpmuludq|vpmaddwd|vpmaddubsw|vpxor|vpsll[dq]|vpsrl[dq]|vpshufb|vperm[a-z0-9]*|vpgather[a-z0-9]*|vpbroadcast[bwdq]|vinserti128|vextracti128|vpsllv[qd]|vpsrlv[qd]|vpsravd|vpmaskmov[dq])[[:space:]]' "${disassembly_tmp}"; then
            avx2_detected=yes
        else
            avx2_detected=no
        fi
        printf 'explicit AVX2 instructions detected: %s\n' "${avx2_detected}"
        printf 'YMM registers detected: %s\n' "${ymm_detected}"
        printf 'ZMM registers detected: %s\n' "${zmm_detected}"
        if [[ "${avx2_detected}" == no && "${ymm_detected}" == no &&
              "${zmm_detected}" == no ]]; then
            printf 'Step result: PASS\n'
        else
            printf 'Step result: FAIL\n'
            objdump_status=1
            overall_status=1
        fi
    else
        objdump_status=$?
        overall_status=1
        printf 'objdump failed with exit status %d\n' "${objdump_status}"
        printf 'Step result: FAIL\n'
    fi

    printf '\n[Generic benchmark execution]\n'
    printf 'Command:'
    printf ' %q' "${benchmark_command[@]}"
    printf '\n'
    "${benchmark_command[@]}" 2>&1 | tee "${raw_tmp}"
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

    printf '\n[CSV generation]\n'
    {
        printf '%s\n' 'mode,message_bytes,iterations,samples,median_seconds,min_seconds,median_mib_per_s,median_ns_per_byte,checksum'
        awk -F, '/^CSV,/{sub(/^CSV,/, ""); print}' "${raw_tmp}"
    } >"${csv_tmp}"
    csv_rows="$(awk 'END{print NR}' "${csv_tmp}")"
    if (( benchmark_status == 0 )) &&
       [[ "${csv_rows}" == 10 ]] &&
       awk -F, 'NF != 9 {exit 1} NR > 1 && ($1 != "single" && $1 != "scalar-batch8") {exit 1}' "${csv_tmp}" &&
       awk -F, 'NR > 1 && $1 == "single" {single++} NR > 1 && $1 == "scalar-batch8" {batch++} END {exit !(single == 5 && batch == 4)}' "${csv_tmp}"; then
        csv_status=0
        printf 'CSV rows including header: %s\n' "${csv_rows}"
        printf 'Step result: PASS\n'
    else
        csv_status=1
        overall_status=1
        printf 'CSV rows including header: %s\n' "${csv_rows}"
        printf 'Step result: FAIL\n'
    fi

    printf '\n[Final Execution Status]\n'
    if (( correctness_status == 0 && compilation_status == 0 &&
          objdump_status == 0 && benchmark_status == 0 && csv_status == 0 )); then
        printf '%s\n' 'PASS: correctness, compilation, instruction inspection, benchmark, and CSV generation succeeded.'
    else
        printf 'FAIL: correctness=%d compilation=%d objdump=%d benchmark=%d csv=%d\n' \
            "${correctness_status}" "${compilation_status}" \
            "${objdump_status}" "${benchmark_status}" "${csv_status}"
    fi

    exit "${overall_status}"
) 2>&1 | tee "${text_tmp}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if (( pipeline_status[1] != 0 )); then
    printf 'Failed to write benchmark record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 "${text_tmp}" "${csv_tmp}"
mv -f -- "${text_tmp}" "${text_output}"
mv -f -- "${csv_tmp}" "${csv_output}"
rm -f -- "${raw_tmp}" "${disassembly_tmp}"
trap - EXIT
printf '\nSaved benchmark record to %s\n' "${text_output}"
printf 'Saved benchmark CSV to %s\n' "${csv_output}"
exit "${pipeline_status[0]}"
