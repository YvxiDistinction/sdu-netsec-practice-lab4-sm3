#!/usr/bin/env bash
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
cd -- "${project_root}"
git_status_before="$(git status --short)"

output_dir="${project_root}/results/x86"
output_file="${output_dir}/avx2_correctness.txt"
mkdir -p -- "${output_dir}"
tmp_file="$(mktemp "${output_dir}/.avx2_correctness.XXXXXX")"
public_disassembly_file="$(mktemp "${output_dir}/.sm3_hash8_objdump.XXXXXX")"
core_disassembly_file="$(mktemp "${output_dir}/.sm3_compress8_objdump.XXXXXX")"
symbol_file="$(mktemp "${output_dir}/.sm3_avx2_nm.XXXXXX")"

cleanup()
{
    rm -f -- "${tmp_file}" "${public_disassembly_file}" \
        "${core_disassembly_file}" "${symbol_file}"
}
trap cleanup EXIT

overall_status=0
last_step_status=0

log()
{
    printf '%s\n' "$*" | tee -a "${tmp_file}"
}

run_step()
{
    local label="$1"
    shift
    local status

    log ""
    log "=== ${label} ==="
    printf 'Command:' | tee -a "${tmp_file}"
    printf ' %q' "$@" | tee -a "${tmp_file}"
    printf '\n' | tee -a "${tmp_file}"

    set +e
    "$@" 2>&1 | tee -a "${tmp_file}"
    status=${PIPESTATUS[0]}
    set -e
    last_step_status=${status}

    if ((status == 0)); then
        log "Result: PASS"
    else
        log "Result: FAIL (exit status ${status})"
        overall_status=1
    fi
}

for required_file in Makefile include/sm3.h include/sm3_avx2.h \
    src/common/sm3.c src/x86/sm3_avx2.c test/sm3_test.c \
    test/sm3_avx2_test.c; do
    if [[ ! -f "${required_file}" ]]; then
        log "FAIL: required file missing: ${required_file}"
        overall_status=1
    fi
done

log "SM3 AVX2 eight-lane correctness record"
log ""
log "=== Environment ==="
log "Current time: $(date --iso-8601=seconds)"
log "uname -a: $(uname -a)"
log "uname -m: $(uname -m)"
log "CPU model: $(awk -F ': ' '/^model name/ { print $2; exit }' /proc/cpuinfo)"
log "GCC version: $(gcc -dumpfullversion -dumpversion)"
log "Git commit: $(git rev-parse HEAD)"
log "Git status --short:"
if [[ -n "${git_status_before}" ]]; then
    printf '%s\n' "${git_status_before}" | tee -a "${tmp_file}"
else
    log "(clean)"
fi

if grep -m1 '^flags' /proc/cpuinfo | grep -qw avx2; then
    avx2_supported=yes
else
    avx2_supported=no
fi
log "CPU AVX2 support detected: ${avx2_supported}"

run_step "Generic correctness tests rebuilt from source" make -B test-generic
if ((last_step_status == 0)); then
    log "Generic correctness tests: PASS"
else
    log "Generic correctness tests: FAIL"
fi

if [[ "${avx2_supported}" == yes ]]; then
    run_step "AVX2 correctness tests rebuilt from source" make -B test-avx2
    if ((last_step_status == 0)); then
        log "AVX2 correctness tests: PASS"
    else
        log "AVX2 correctness tests: FAIL"
    fi

    run_step "AVX2 ASan and UBSan tests rebuilt from source" \
        make -B test-avx2-sanitize
    if ((last_step_status == 0)); then
        log "AVX2 sanitizer tests: PASS"
    else
        log "AVX2 sanitizer tests: FAIL"
    fi
else
    log ""
    log "=== AVX2 tests ==="
    log "AVX2 correctness tests: SKIP (CPU AVX2 support not detected)"
    log "AVX2 sanitizer tests: SKIP (CPU AVX2 support not detected)"
    overall_status=1
fi

log ""
log "=== AVX2 routine instruction inspection ==="
disassembly_status=0
avx2_object="build/avx2/sm3_avx2.o"
if [[ -f "${avx2_object}" ]] && command -v objdump >/dev/null 2>&1 \
    && command -v nm >/dev/null 2>&1; then
    log "Command: objdump -d -M intel --disassemble=sm3_hash8_avx2 ${avx2_object}"
    if ! objdump -d -M intel --disassemble=sm3_hash8_avx2 \
        "${avx2_object}" >"${public_disassembly_file}"; then
        log "Public AVX2 routine disassembly: FAIL"
        disassembly_status=1
    fi

    log "Command: nm -C ${avx2_object}"
    if nm -C "${avx2_object}" >"${symbol_file}"; then
        core_symbol="$(awk '$2 ~ /^[tT]$/ && $3 ~ /^sm3_compress8/ {
            if (symbol == "") symbol = $3
        } END { print symbol }' "${symbol_file}")"
    else
        core_symbol=""
        log "AVX2 object symbol inspection: FAIL"
        disassembly_status=1
    fi

    if [[ -n "${core_symbol}" ]]; then
        log "AVX2 compression core symbol: ${core_symbol}"
        log "Command: objdump -d -M intel --disassemble=${core_symbol} ${avx2_object}"
        if ! objdump -d -M intel --disassemble="${core_symbol}" \
            "${avx2_object}" >"${core_disassembly_file}"; then
            log "AVX2 compression core disassembly: FAIL"
            disassembly_status=1
        fi
    else
        log "AVX2 compression core symbol: inlined or unavailable; inspecting public routine"
        cp -- "${public_disassembly_file}" "${core_disassembly_file}"
    fi

    if grep -Eq '\bymm[0-9]+\b' "${core_disassembly_file}"; then
        log "YMM registers detected in AVX2 routine: yes"
    else
        log "YMM registers detected in AVX2 routine: no"
        disassembly_status=1
    fi
    if grep -Eq '\b(vpaddd|vpxor|vpslld|vpsrld|vpand|vpandn|vpor|vpshufb|vperm)\b' \
        "${core_disassembly_file}"; then
        log "Explicit AVX2 integer instructions detected: yes"
    else
        log "Explicit AVX2 integer instructions detected: no"
        disassembly_status=1
    fi
    if grep -Eq '\b(rax|rbx|rcx|rdx|rsi|rdi|rbp|rsp|r8|r9|r10|r11|r12|r13|r14|r15)\b' \
        "${core_disassembly_file}"; then
        log "General-purpose registers detected in AVX2 routine: yes"
    else
        log "General-purpose registers detected in AVX2 routine: no"
        disassembly_status=1
    fi
    if grep -Eq '\bzmm[0-9]+\b|avx512|vpternlog|vprol' \
        "${core_disassembly_file}"; then
        log "ZMM/AVX-512 detected: yes"
        disassembly_status=1
    else
        log "ZMM/AVX-512 detected: no"
    fi
else
    log "Instruction inspection: FAIL (object, objdump, or nm unavailable)"
    disassembly_status=1
fi

if ((disassembly_status == 0)); then
    log "Disassembly checks: PASS"
else
    log "Disassembly checks: FAIL"
    overall_status=1
fi

log ""
log "=== Overall Conclusion ==="
if ((overall_status == 0)); then
    log "Overall Conclusion: PASS"
    log "PASS: generic regression, AVX2 correctness, sanitizers, and instruction inspection passed."
else
    log "Overall Conclusion: FAIL"
    log "FAIL: one or more required checks failed or were skipped."
fi

chmod 0644 -- "${tmp_file}"
mv -f -- "${tmp_file}" "${output_file}"
trap - EXIT
rm -f -- "${public_disassembly_file}" "${core_disassembly_file}" \
    "${symbol_file}"

exit "${overall_status}"
