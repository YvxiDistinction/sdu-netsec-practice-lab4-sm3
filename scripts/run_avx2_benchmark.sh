#!/usr/bin/env bash
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
cd -- "${project_root}"

output_dir="${project_root}/results/x86"
text_output="${output_dir}/avx2_benchmark.txt"
csv_output="${output_dir}/avx2_benchmark.csv"
speedup_output="${output_dir}/avx2_speedup.csv"
benchmark_binary="${project_root}/build/avx2-bench/sm3_avx2_bench"
requested_cpu="${SM3_BENCH_CPU:-0}"

required_files=(
    Makefile
    include/sm3.h
    include/sm3_avx2.h
    src/common/sm3.c
    src/x86/sm3_avx2.c
    test/sm3_test.c
    test/sm3_avx2_test.c
    bench/sm3_avx2_bench.c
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

mkdir -p -- "${output_dir}"
git_status_before="$(git status --short)"
record_time="$(date --iso-8601=seconds)"
uname_all="$(uname -a)"
cpu_model="$(LC_ALL=C lscpu | awk -F: '/^Model name:/ && model == "" {
    sub(/^[[:space:]]+/, "", $2); model = $2
} END { print model }')"
cpu_topology="$(LC_ALL=C lscpu -e=CPU,CORE,SOCKET,ONLINE,MAXMHZ,MINMHZ 2>&1 || true)"
gcc_version="$(gcc -dumpfullversion -dumpversion)"
git_commit="$(git rev-parse HEAD)"

if grep -m1 '^flags' /proc/cpuinfo | grep -qw avx2; then
    avx2_supported=yes
else
    avx2_supported=no
fi

taskset_available=no
taskset_used=no
actual_cpu=unbound
affinity_status=1
taskset_note='taskset is not available; benchmark execution is forbidden.'
if command -v taskset >/dev/null 2>&1; then
    taskset_available=yes
    if taskset -c "${requested_cpu}" true >/dev/null 2>&1; then
        taskset_used=yes
        actual_cpu="${requested_cpu}"
        affinity_status=0
        taskset_note="taskset binding enabled for logical CPU ${requested_cpu}."
    else
        taskset_note="taskset cannot select logical CPU ${requested_cpu}; benchmark execution is forbidden."
    fi
fi

text_tmp="$(mktemp "${output_dir}/.avx2_benchmark.XXXXXX")"
csv_tmp="$(mktemp "${output_dir}/.avx2_benchmark_csv.XXXXXX")"
speedup_tmp="$(mktemp "${output_dir}/.avx2_speedup_csv.XXXXXX")"
raw_tmp="$(mktemp "${output_dir}/.avx2_benchmark_raw.XXXXXX")"
build_commands_tmp="$(mktemp "${output_dir}/.avx2_benchmark_build.XXXXXX")"
symbol_tmp="$(mktemp "${output_dir}/.avx2_benchmark_nm.XXXXXX")"
core_disassembly_tmp="$(mktemp "${output_dir}/.avx2_benchmark_core.XXXXXX")"
trap 'rm -f -- "${text_tmp}" "${csv_tmp}" "${speedup_tmp}" \
    "${raw_tmp}" "${build_commands_tmp}" "${symbol_tmp}" \
    "${core_disassembly_tmp}"' EXIT

set +e
(
    overall_status=0
    last_status=0

    run_step()
    {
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

    printf 'Paired Scalar and AVX2 SM3 Benchmark Record\n'
    printf '===========================================\n'
    printf '\n[Environment]\n'
    printf 'Time: %s\n' "${record_time}"
    printf 'uname -a: %s\n' "${uname_all}"
    printf 'CPU model: %s\n' "${cpu_model:-unavailable}"
    printf 'GCC: %s\n' "${gcc_version}"
    printf 'Git commit: %s\n' "${git_commit}"
    printf '%s\n' 'Git status --short:'
    if [[ -n "${git_status_before}" ]]; then
        printf '%s\n' "${git_status_before}"
    else
        printf '%s\n' '(clean)'
    fi
    printf 'CPU AVX2 support detected: %s\n' "${avx2_supported}"
    printf 'taskset available: %s\n' "${taskset_available}"
    printf 'taskset used: %s\n' "${taskset_used}"
    printf 'requested CPU: %s\n' "${requested_cpu}"
    printf 'actual benchmark CPU: %s\n' "${actual_cpu}"
    printf 'taskset note: %s\n' "${taskset_note}"
    printf '%s\n' 'Scope note: scalar-batch8 and avx2-batch8 run in one process on identical messages.'
    printf '%s\n' 'Scope note: official generic and AVX2 experiments use logical CPU 0.'
    printf '%s\n' 'Scope note: WSL topology may not reliably distinguish P-cores from E-cores.'
    printf '%s\n' 'Scope note: results compare implementations on this x86 machine only.'
    printf '%s\n' 'Scope note: do not compare these absolute results directly with Kunpeng.'
    printf '\n[Logical CPU topology]\n'
    printf '%s\n' 'Command: lscpu -e=CPU,CORE,SOCKET,ONLINE,MAXMHZ,MINMHZ'
    printf '%s\n' "${cpu_topology:-Topology fields unavailable.}"

    if [[ "${avx2_supported}" != yes ]]; then
        printf '%s\n' 'FAIL: CPU AVX2 support was not detected.'
        overall_status=1
    fi
    if ((affinity_status != 0)); then
        printf '%s\n' 'FAIL: required taskset CPU binding is unavailable.'
        overall_status=1
    fi

    run_step 'Generic correctness prerequisite' make -B test-generic
    generic_status=${last_status}
    run_step 'AVX2 correctness prerequisite' make -B test-avx2
    avx2_correctness_status=${last_status}
    run_step 'AVX2 benchmark compilation' make -B bench-avx2
    compilation_status=${last_status}

    printf '\n[Compilation isolation]\n'
    printf '%s\n' 'Command: make -n -B bench-avx2'
    if make -n -B bench-avx2 >"${build_commands_tmp}"; then
        cat "${build_commands_tmp}"
        generic_line="$(awk 'index($0, "-c src/common/sm3.c ") {print}' \
            "${build_commands_tmp}")"
        avx2_line="$(awk 'index($0, "-c src/x86/sm3_avx2.c ") {print}' \
            "${build_commands_tmp}")"
        main_line="$(awk 'index($0, "-c bench/sm3_avx2_bench.c ") {print}' \
            "${build_commands_tmp}")"
        isolation_status=0

        if [[ -n "${main_line}" && "${main_line}" != *' -mavx2 '* ]]; then
            printf '%s\n' 'benchmark main object compiled with AVX2: no'
        else
            printf '%s\n' 'benchmark main object compiled with AVX2: yes or unavailable'
            isolation_status=1
        fi
        if [[ -n "${generic_line}" && "${generic_line}" != *' -mavx2 '* ]]; then
            printf '%s\n' 'generic SM3 object compiled with AVX2: no'
        else
            printf '%s\n' 'generic SM3 object compiled with AVX2: yes or unavailable'
            isolation_status=1
        fi
        if [[ -n "${avx2_line}" && "${avx2_line}" == *' -mavx2 '* ]]; then
            printf '%s\n' 'AVX2 SM3 object compiled with AVX2: yes'
        else
            printf '%s\n' 'AVX2 SM3 object compiled with AVX2: no or unavailable'
            isolation_status=1
        fi
    else
        isolation_status=1
        printf '%s\n' 'Unable to inspect benchmark build commands.'
    fi
    if ((isolation_status == 0)); then
        printf '%s\n' 'Compilation isolation: PASS'
    else
        printf '%s\n' 'Compilation isolation: FAIL'
        overall_status=1
    fi

    printf '\n[AVX2 object instruction inspection]\n'
    disassembly_status=0
    avx2_object='build/avx2-bench/sm3_avx2.o'
    if ((compilation_status != 0)); then
        printf '%s\n' 'Instruction inspection skipped because compilation failed.'
        disassembly_status=1
    elif ! command -v objdump >/dev/null 2>&1 ||
         ! command -v nm >/dev/null 2>&1; then
        printf '%s\n' 'objdump or nm is unavailable.'
        disassembly_status=1
    else
        printf 'Command: nm -C %s\n' "${avx2_object}"
        if nm -C "${avx2_object}" >"${symbol_tmp}"; then
            core_symbol="$(awk '$2 ~ /^[tT]$/ && $3 ~ /^sm3_compress8/ {
                if (symbol == "") symbol = $3
            } END {print symbol}' "${symbol_tmp}")"
        else
            core_symbol=''
        fi
        if [[ -z "${core_symbol}" ]]; then
            core_symbol='sm3_hash8_avx2'
            printf '%s\n' 'Static core was inlined; inspecting public AVX2 routine.'
        fi
        printf 'AVX2 core symbol inspected: %s\n' "${core_symbol}"
        printf 'Command: objdump -d -M intel --disassemble=%s %s\n' \
            "${core_symbol}" "${avx2_object}"
        if objdump -d -M intel --disassemble="${core_symbol}" \
            "${avx2_object}" >"${core_disassembly_tmp}"; then
            if grep -Eq '\bymm[0-9]+\b' "${core_disassembly_tmp}"; then
                printf '%s\n' 'YMM registers detected in AVX2 routine: yes'
            else
                printf '%s\n' 'YMM registers detected in AVX2 routine: no'
                disassembly_status=1
            fi
            if grep -Eq '\b(vpaddd|vpxor|vpslld|vpsrld|vpand|vpandn|vpor|vpshufb|vperm)\b' \
                "${core_disassembly_tmp}"; then
                printf '%s\n' 'explicit AVX2 integer instructions detected: yes'
            else
                printf '%s\n' 'explicit AVX2 integer instructions detected: no'
                disassembly_status=1
            fi
            if grep -Eq '\bzmm[0-9]+\b|avx512|vpternlog|vprol' \
                "${core_disassembly_tmp}"; then
                printf '%s\n' 'ZMM/AVX-512 detected: yes'
                disassembly_status=1
            else
                printf '%s\n' 'ZMM/AVX-512 detected: no'
            fi
        else
            printf '%s\n' 'AVX2 core disassembly failed.'
            disassembly_status=1
        fi
    fi
    if ((disassembly_status == 0)); then
        printf '%s\n' 'Disassembly checks: PASS'
    else
        printf '%s\n' 'Disassembly checks: FAIL'
        overall_status=1
    fi

    printf '\n[Paired benchmark execution]\n'
    benchmark_status=1
    if ((generic_status == 0 && avx2_correctness_status == 0 &&
         compilation_status == 0 && isolation_status == 0 &&
         disassembly_status == 0 && affinity_status == 0)) &&
       [[ "${avx2_supported}" == yes ]]; then
        printf 'Command: taskset -c %q %q\n' "${requested_cpu}" \
            "${benchmark_binary}"
        taskset -c "${requested_cpu}" "${benchmark_binary}" 2>&1 | \
            tee "${raw_tmp}"
        benchmark_pipeline=("${PIPESTATUS[@]}")
        if ((benchmark_pipeline[0] == 0 && benchmark_pipeline[1] == 0)); then
            benchmark_status=0
            printf '%s\n' 'Step result: PASS'
        else
            printf 'Step result: FAIL (benchmark=%d, tee=%d)\n' \
                "${benchmark_pipeline[0]}" "${benchmark_pipeline[1]}"
            overall_status=1
        fi
    else
        printf '%s\n' 'Benchmark skipped because a prerequisite failed.'
        overall_status=1
    fi

    printf '\n[CSV and speedup generation]\n'
    {
        printf '%s\n' 'mode,message_bytes,iterations,samples,median_seconds,min_seconds,median_mib_per_s,median_ns_per_byte,checksum,measured_fold'
        awk -F, '/^CSV,/{sub(/^CSV,/, ""); print}' "${raw_tmp}"
    } >"${csv_tmp}"
    {
        printf '%s\n' 'message_bytes,scalar_mib_per_s,avx2_mib_per_s,scalar_ns_per_byte,avx2_ns_per_byte,speedup'
        awk -F, '/^SPEEDUP_CSV,/{sub(/^SPEEDUP_CSV,/, ""); print}' \
            "${raw_tmp}"
    } >"${speedup_tmp}"

    csv_rows="$(awk 'END{print NR}' "${csv_tmp}")"
    speedup_rows="$(awk 'END{print NR}' "${speedup_tmp}")"
    csv_status=0
    if ((benchmark_status != 0)) || [[ "${csv_rows}" != 9 ]] ||
       [[ "${speedup_rows}" != 5 ]]; then
        csv_status=1
    fi
    if ! awk -F, '
        NF != 10 {exit 1}
        NR > 1 {
            if ($1 != "scalar-batch8" && $1 != "avx2-batch8") exit 1
            if ($2 <= 0 || $3 <= 0 || $4 != 7 || $5 <= 0 || $6 <= 0 ||
                $7 <= 0 || $8 <= 0 || $9 == "" || $10 == "") exit 1
            if (tolower($0) ~ /(^|,)(nan|inf|-inf)(,|$)/) exit 1
        }
    ' "${csv_tmp}"; then
        csv_status=1
    fi
    if ! awk -F, '
        NR == 1 {next}
        $1 == "scalar-batch8" {s[$2]=$9; sf[$2]=$10; sc[$2]++}
        $1 == "avx2-batch8" {a[$2]=$9; af[$2]=$10; ac[$2]++}
        END {
            count=0
            for (len in s) {
                if (sc[len] != 1 || ac[len] != 1 || s[len] != a[len] ||
                    sf[len] != af[len]) exit 1
                count++
            }
            exit !(count == 4)
        }
    ' "${csv_tmp}"; then
        csv_status=1
    fi
    if ! awk -F, '
        NF != 6 {exit 1}
        NR > 1 {
            if ($1 <= 0 || $2 <= 0 || $3 <= 0 || $4 <= 0 || $5 <= 0 ||
                $6 <= 0) exit 1
            by_mib=$3/$2; by_ns=$4/$5
            d1=by_mib-$6; if (d1 < 0) d1=-d1
            d2=by_mib-by_ns; if (d2 < 0) d2=-d2
            if (d1/by_mib > 0.002 || d2/by_mib > 0.002) exit 1
        }
    ' "${speedup_tmp}"; then
        csv_status=1
    fi
    if ! awk '
        /^SAMPLE / {
            len=iter=total=0
            for (i=1; i<=NF; i++) {
                split($i, pair, "=")
                if (pair[1] == "message_bytes") len=pair[2]+0
                if (pair[1] == "iterations") iter=pair[2]+0
                if (pair[1] == "total_bytes") total=pair[2]+0
            }
            if (total != 8*len*iter) exit 1
            count++
        }
        END {exit !(count == 56)}
    ' "${raw_tmp}"; then
        csv_status=1
    fi

    printf 'benchmark CSV rows including header: %s\n' "${csv_rows}"
    printf 'speedup CSV rows including header: %s\n' "${speedup_rows}"
    if ((csv_status == 0)); then
        printf '%s\n' 'CSV and speedup validation: PASS'
    else
        printf '%s\n' 'CSV and speedup validation: FAIL'
        overall_status=1
    fi

    printf '\n[Final Execution Status]\n'
    if ((overall_status == 0 && generic_status == 0 &&
         avx2_correctness_status == 0 && compilation_status == 0 &&
         isolation_status == 0 && disassembly_status == 0 &&
         benchmark_status == 0 && csv_status == 0)); then
        printf '%s\n' 'Overall Conclusion: PASS'
    else
        printf '%s\n' 'Overall Conclusion: FAIL'
    fi

    exit "${overall_status}"
) 2>&1 | tee "${text_tmp}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if ((pipeline_status[1] != 0)); then
    printf 'Failed to write benchmark record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 -- "${text_tmp}" "${csv_tmp}" "${speedup_tmp}"
mv -f -- "${text_tmp}" "${text_output}"
mv -f -- "${csv_tmp}" "${csv_output}"
mv -f -- "${speedup_tmp}" "${speedup_output}"
rm -f -- "${raw_tmp}" "${build_commands_tmp}" "${symbol_tmp}" \
    "${core_disassembly_tmp}"
trap - EXIT

printf '\nSaved benchmark record to %s\n' "${text_output}"
printf 'Saved benchmark CSV to %s\n' "${csv_output}"
printf 'Saved speedup CSV to %s\n' "${speedup_output}"
exit "${pipeline_status[0]}"
