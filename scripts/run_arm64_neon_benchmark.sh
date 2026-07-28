#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

required_files=(
    "${project_root}/Makefile"
    "${project_root}/include/sm3.h"
    "${project_root}/include/sm3_neon.h"
    "${project_root}/src/common/sm3.c"
    "${project_root}/src/arm64/sm3_neon.c"
    "${project_root}/test/sm3_test.c"
    "${project_root}/test/sm3_neon_test.c"
    "${project_root}/bench/sm3_neon_bench.c"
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
    printf 'ERROR: ARM64 NEON benchmark requires aarch64; detected %s, not aarch64.\n' \
        "${architecture}" >&2
    exit 1
fi

if awk '
    /^[[:space:]]*Features[[:space:]]*:/ {
        for (i = 2; i <= NF; ++i) {
            if ($i == "asimd") found = 1
        }
    }
    END { exit(found ? 0 : 1) }
' /proc/cpuinfo; then
    asimd_available="yes"
else
    printf 'ERROR: ARM Advanced SIMD/NEON (asimd) is unavailable.\n' >&2
    exit 1
fi

requested_cpu="${SM3_BENCH_CPU:-0}"
if [[ ! "${requested_cpu}" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: SM3_BENCH_CPU must be a non-negative integer.\n' >&2
    exit 2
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
text_output="${output_dir}/neon_benchmark.txt"
csv_output="${output_dir}/neon_benchmark.csv"
speedup_output="${output_dir}/neon_speedup.csv"
benchmark_binary="${project_root}/build/neon-bench/sm3_neon_bench"
neon_object="${project_root}/build/neon-bench/sm3_neon.o"

mkdir -p -- "${output_dir}"
text_tmp="$(mktemp "${output_dir}/.neon_benchmark.XXXXXX")"
csv_tmp="$(mktemp "${output_dir}/.neon_benchmark_csv.XXXXXX")"
speedup_tmp="$(mktemp "${output_dir}/.neon_speedup_csv.XXXXXX")"
raw_tmp="$(mktemp "${output_dir}/.neon_benchmark_raw.XXXXXX")"
build_commands_tmp="$(mktemp "${output_dir}/.neon_benchmark_build.XXXXXX")"
symbol_tmp="$(mktemp "${output_dir}/.neon_benchmark_nm.XXXXXX")"
core_disassembly_tmp="$(mktemp "${output_dir}/.neon_benchmark_core.XXXXXX")"
trap 'rm -f -- "${text_tmp}" "${csv_tmp}" "${speedup_tmp}" \
    "${raw_tmp}" "${build_commands_tmp}" "${symbol_tmp}" \
    "${core_disassembly_tmp}"' EXIT

cd -- "${project_root}"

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

    printf 'SM3 ARM64 Paired Scalar and NEON Benchmark Record\n'
    printf '================================================\n'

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
    if ((binding_status == 0)); then
        printf 'actual benchmark CPU: %s\n' "${requested_cpu}"
        printf 'Step result: PASS\n'
    else
        printf 'actual benchmark CPU: unavailable\n'
        printf 'Step result: FAIL\n'
        overall_status=1
    fi

    printf '\n[Comparison Scope]\n'
    printf '%s\n' 'scalar-batch4 sequentially hashes four independent messages.'
    printf '%s\n' 'neon-batch4 hashes the same four messages with one four-lane call.'
    printf '%s\n' 'Both modes process exactly four times message_bytes per iteration.'
    printf '%s\n' 'This is a batch-throughput comparison, not single-message latency speedup.'
    printf '%s\n' 'Results are for same-platform Kunpeng implementation comparison only.'
    printf '%s\n' 'Do not compare absolute throughput directly with WSL x86 results.'

    run_step 'Generic correctness prerequisite' make test-generic
    generic_status=${last_status}
    run_step 'NEON correctness prerequisite' make test-neon
    neon_correctness_status=${last_status}
    run_step 'NEON benchmark compilation' make -B bench-neon
    compilation_status=${last_status}

    printf '\n[Compilation Isolation]\n'
    printf '%s\n' 'Command: make -n -B bench-neon'
    isolation_status=0
    if make -n -B bench-neon >"${build_commands_tmp}"; then
        cat "${build_commands_tmp}"
        generic_line="$(awk 'index($0, "-c src/common/sm3.c ") {print}' \
            "${build_commands_tmp}")"
        neon_line="$(awk 'index($0, "-c src/arm64/sm3_neon.c ") {print}' \
            "${build_commands_tmp}")"
        main_line="$(awk 'index($0, "-c bench/sm3_neon_bench.c ") {print}' \
            "${build_commands_tmp}")"
        link_line="$(awk 'index($0, "build/neon-bench/sm3_neon_bench") &&
            index($0, " -c ") == 0 {print}' "${build_commands_tmp}")"

        if [[ -n "${main_line}" &&
              "${main_line}" != *' -march=armv8-a+simd '* ]]; then
            printf '%s\n' 'benchmark main object uses NEON compile flag: no'
        else
            printf '%s\n' 'benchmark main object uses NEON compile flag: yes or unavailable'
            isolation_status=1
        fi
        if [[ -n "${generic_line}" &&
              "${generic_line}" != *' -march=armv8-a+simd '* ]]; then
            printf '%s\n' 'generic object uses NEON compile flag: no'
        else
            printf '%s\n' 'generic object uses NEON compile flag: yes or unavailable'
            isolation_status=1
        fi
        if [[ -n "${neon_line}" &&
              "${neon_line}" == *' -march=armv8-a+simd '* ]]; then
            printf '%s\n' 'NEON algorithm object uses NEON compile flag: yes'
        else
            printf '%s\n' 'NEON algorithm object uses NEON compile flag: no or unavailable'
            isolation_status=1
        fi
        if [[ -n "${link_line}" &&
              "${link_line}" != *' -march=armv8-a+simd '* ]]; then
            printf '%s\n' 'link command globally enables NEON flag: no'
        else
            printf '%s\n' 'link command globally enables NEON flag: yes or unavailable'
            isolation_status=1
        fi
        if grep -Eiq -- '(-march=native|-mtune=native|-flto|-pthread|[+]sve|[+]sm3)' \
            "${build_commands_tmp}"; then
            printf '%s\n' 'forbidden native/SVE/SM3/LTO/thread flags detected: yes'
            isolation_status=1
        else
            printf '%s\n' 'forbidden native/SVE/SM3/LTO/thread flags detected: no'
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

    printf '\n[NEON Compression Core Instruction Inspection]\n'
    disassembly_status=0
    if ((compilation_status != 0)); then
        printf '%s\n' 'Instruction inspection skipped because compilation failed.'
        disassembly_status=1
    elif ! command -v objdump >/dev/null 2>&1 ||
         ! command -v nm >/dev/null 2>&1; then
        printf '%s\n' 'objdump or nm is unavailable.'
        disassembly_status=1
    else
        printf 'Command: nm -C %s\n' "${neon_object}"
        if nm -C "${neon_object}" >"${symbol_tmp}"; then
            core_symbol="$(awk '$2 ~ /^[tT]$/ && $3 == "sm3_compress4_neon" {
                print $3
                exit
            }' "${symbol_tmp}")"
        else
            core_symbol=''
        fi
        if [[ -z "${core_symbol}" ]]; then
            printf '%s\n' 'NEON compression core symbol was not found.'
            disassembly_status=1
        else
            printf 'NEON compression core symbol: %s\n' "${core_symbol}"
            printf 'Command: objdump -d --disassemble=%s %s\n' \
                "${core_symbol}" "${neon_object}"
            if objdump -d --disassemble="${core_symbol}" \
                "${neon_object}" >"${core_disassembly_tmp}"; then
                if grep -Eiq '\b(v[0-9]+[.][0-9]+[bhsd]|q[0-9]+)\b' \
                    "${core_disassembly_tmp}"; then
                    vector_registers=yes
                else
                    vector_registers=no
                    disassembly_status=1
                fi
                if grep -Eiq '[[:space:]](add|sub|mul|and|orr|eor|shl|sshr|ushr|ext|tbl|movi|dup|ldr|str|ld1|st1)[[:space:]].*\b(v[0-9]+[.][0-9]+[bhsd]|q[0-9]+)\b' \
                    "${core_disassembly_tmp}"; then
                    asimd_instructions=yes
                else
                    asimd_instructions=no
                    disassembly_status=1
                fi
                if grep -Eiq '\b([xw][0-9]+|sp)\b' \
                    "${core_disassembly_tmp}"; then
                    general_registers=yes
                else
                    general_registers=no
                    disassembly_status=1
                fi
                if grep -Eiq '\b(z[0-9]+[.][bhsd]|p[0-9]+)\b' \
                    "${core_disassembly_tmp}"; then
                    sve_detected=yes
                    disassembly_status=1
                else
                    sve_detected=no
                fi
                if grep -Eiq '\b(sm3ss1|sm3tt1a|sm3tt1b|sm3tt2a|sm3tt2b|sm3partw1|sm3partw2)\b' \
                    "${core_disassembly_tmp}"; then
                    arm_sm3_detected=yes
                    disassembly_status=1
                else
                    arm_sm3_detected=no
                fi
                if grep -Eiq '\b(ymm|zmm)[0-9]+\b' \
                    "${core_disassembly_tmp}"; then
                    x86_vector_detected=yes
                    disassembly_status=1
                else
                    x86_vector_detected=no
                fi
                printf 'NEON/ASIMD vector registers detected: %s\n' \
                    "${vector_registers}"
                printf 'explicit ASIMD integer instructions detected: %s\n' \
                    "${asimd_instructions}"
                printf 'general-purpose registers detected: %s\n' \
                    "${general_registers}"
                printf 'SVE detected: %s\n' "${sve_detected}"
                printf 'ARM SM3 extension instructions detected: %s\n' \
                    "${arm_sm3_detected}"
                printf 'x86 YMM/ZMM detected: %s\n' "${x86_vector_detected}"
            else
                printf '%s\n' 'NEON compression core disassembly failed.'
                disassembly_status=1
            fi
        fi
    fi
    if ((disassembly_status == 0)); then
        printf '%s\n' 'Disassembly checks: PASS'
    else
        printf '%s\n' 'Disassembly checks: FAIL'
        overall_status=1
    fi

    printf '\n[Paired Benchmark Execution]\n'
    benchmark_status=1
    if ((binding_status == 0 && generic_status == 0 &&
         neon_correctness_status == 0 && compilation_status == 0 &&
         isolation_status == 0 && disassembly_status == 0)); then
        printf 'Command: taskset -c %q %q\n' \
            "${requested_cpu}" "${benchmark_binary}"
        taskset -c "${requested_cpu}" "${benchmark_binary}" 2>&1 |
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

    printf '\n[CSV and Speedup Generation]\n'
    {
        printf '%s\n' 'mode,message_bytes,iterations,samples,median_seconds,min_seconds,median_mib_per_s,median_ns_per_byte,checksum'
        awk -F, 'BEGIN {OFS=","} /^CSV,/ {
            print $2,$3,$4,$5,$6,$7,$8,$9,$10
        }' "${raw_tmp}"
    } >"${csv_tmp}"
    {
        printf '%s\n' 'message_bytes,scalar_mib_per_s,neon_mib_per_s,scalar_ns_per_byte,neon_ns_per_byte,speedup'
        awk -F, '/^SPEEDUP_CSV,/{sub(/^SPEEDUP_CSV,/, ""); print}' \
            "${raw_tmp}"
    } >"${speedup_tmp}"

    csv_rows="$(awk 'END {print NR}' "${csv_tmp}")"
    speedup_rows="$(awk 'END {print NR}' "${speedup_tmp}")"
    csv_status=0
    if ((benchmark_status != 0)) || [[ "${csv_rows}" != 9 ]] ||
       [[ "${speedup_rows}" != 5 ]]; then
        csv_status=1
    fi
    if ! awk -F, '
        BEGIN {
            expected["scalar-batch4" SUBSEP "64"] = 1
            expected["scalar-batch4" SUBSEP "1024"] = 1
            expected["scalar-batch4" SUBSEP "16384"] = 1
            expected["scalar-batch4" SUBSEP "1048576"] = 1
            expected["neon-batch4" SUBSEP "64"] = 1
            expected["neon-batch4" SUBSEP "1024"] = 1
            expected["neon-batch4" SUBSEP "16384"] = 1
            expected["neon-batch4" SUBSEP "1048576"] = 1
        }
        NF != 9 {bad = 1}
        NR == 1 {next}
        {
            for (i = 1; i <= 9; ++i)
                if ($i == "" || tolower($i) ~ /^(nan|inf|-inf)$/) bad = 1
            if ($3 !~ /^[0-9]+$/ || $3 + 0 <= 0 || $4 != 7) bad = 1
            for (i = 5; i <= 8; ++i)
                if ($i + 0 <= 0) bad = 1
            if ($9 !~ /^[0-9a-fA-F]+$/ || length($9) != 16) bad = 1
            key = $1 SUBSEP $2
            if (!(key in expected) || ++seen[key] != 1) bad = 1
        }
        END {
            if (NR != 9) bad = 1
            for (key in expected) if (seen[key] != 1) bad = 1
            exit bad
        }
    ' "${csv_tmp}"; then
        csv_status=1
    fi
    if ! awk -F, '
        NR == 1 {next}
        $1 == "scalar-batch4" {s[$2]=$9; sc[$2]++}
        $1 == "neon-batch4" {n[$2]=$9; nc[$2]++}
        END {
            count=0
            for (len in s) {
                if (sc[len] != 1 || nc[len] != 1 || s[len] != n[len]) exit 1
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
            for (i = 1; i <= 6; ++i)
                if ($i == "" || tolower($i) ~ /^(nan|inf|-inf)$/) exit 1
            if ($1 <= 0 || $2 <= 0 || $3 <= 0 || $4 <= 0 ||
                $5 <= 0 || $6 <= 0) exit 1
            by_mib=$3/$2
            by_ns=$4/$5
            d1=by_mib-$6; if (d1 < 0) d1=-d1
            d2=by_mib-by_ns; if (d2 < 0) d2=-d2
            if (d1/by_mib > 0.002 || d2/by_mib > 0.002) exit 1
            seen[$1]++
        }
        END {
            if (NR != 5) exit 1
            split("64 1024 16384 1048576", lengths, " ")
            for (i = 1; i <= 4; ++i)
                if (seen[lengths[i]] != 1) exit 1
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
            if (total != 4*len*iter) exit 1
            count++
        }
        END {exit !(count == 56)}
    ' "${raw_tmp}"; then
        csv_status=1
    fi
    if ! awk -F, '
        /^CSV,/ {
            mode=$2; len=$3; checksum=$10; fold=$11
            if (mode == "scalar-batch4") {s[len]=checksum; sf[len]=fold}
            if (mode == "neon-batch4") {n[len]=checksum; nf[len]=fold}
        }
        END {
            count=0
            for (len in s) {
                if (s[len] != n[len] || sf[len] != nf[len] ||
                    s[len] == "" || sf[len] == "") exit 1
                count++
            }
            exit !(count == 4)
        }
    ' "${raw_tmp}"; then
        csv_status=1
    fi

    printf 'benchmark CSV rows including header: %s\n' "${csv_rows}"
    printf 'benchmark CSV fields per row: 9\n'
    printf 'speedup CSV rows including header: %s\n' "${speedup_rows}"
    if ((csv_status == 0)); then
        printf '%s\n' 'CSV, checksum, measured-fold, and speedup validation: PASS'
    else
        printf '%s\n' 'CSV, checksum, measured-fold, or speedup validation: FAIL'
        overall_status=1
    fi

    printf '\n[Step Exit Status]\n'
    printf 'CPU binding exit status: %d\n' "${binding_status}"
    printf 'Generic test exit status: %d\n' "${generic_status}"
    printf 'NEON test exit status: %d\n' "${neon_correctness_status}"
    printf 'Benchmark compilation exit status: %d\n' "${compilation_status}"
    printf 'Compilation isolation exit status: %d\n' "${isolation_status}"
    printf 'Disassembly exit status: %d\n' "${disassembly_status}"
    printf 'Benchmark exit status: %d\n' "${benchmark_status}"
    printf 'CSV validation exit status: %d\n' "${csv_status}"

    printf '\n[Overall Conclusion]\n'
    if ((overall_status == 0 && binding_status == 0 &&
         generic_status == 0 && neon_correctness_status == 0 &&
         compilation_status == 0 && isolation_status == 0 &&
         disassembly_status == 0 && benchmark_status == 0 &&
         csv_status == 0)); then
        printf '%s\n' 'Overall Conclusion: PASS'
        printf '%s\n' 'PASS: paired ARM64 scalar-batch4 and neon-batch4 benchmark completed successfully.'
    else
        printf '%s\n' 'Overall Conclusion: FAIL'
    fi

    exit "${overall_status}"
) 2>&1 | tee "${text_tmp}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if ((pipeline_status[1] != 0)); then
    printf 'ERROR: unable to write ARM64 NEON benchmark record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 -- "${text_tmp}"
mv -f -- "${text_tmp}" "${text_output}"
if ((pipeline_status[0] == 0)); then
    chmod 0644 -- "${csv_tmp}" "${speedup_tmp}"
    mv -f -- "${csv_tmp}" "${csv_output}"
    mv -f -- "${speedup_tmp}" "${speedup_output}"
    printf 'Saved ARM64 NEON benchmark CSV to %s\n' "${csv_output}"
    printf 'Saved ARM64 NEON speedup CSV to %s\n' "${speedup_output}"
else
    rm -f -- "${csv_tmp}" "${speedup_tmp}"
    printf '%s\n' 'CSV files were not installed because validation failed.'
fi
rm -f -- "${raw_tmp}" "${build_commands_tmp}" "${symbol_tmp}" \
    "${core_disassembly_tmp}"
trap - EXIT
printf 'Saved ARM64 NEON benchmark record to %s\n' "${text_output}"
exit "${pipeline_status[0]}"
