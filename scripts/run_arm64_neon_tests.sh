#!/usr/bin/env bash
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

if [[ ! -d "${project_root}/.git" ]]; then
    printf 'ERROR: unable to locate the SM3 repository root.\n' >&2
    exit 1
fi

architecture="$(uname -m)"
if [[ "${architecture}" != "aarch64" ]]; then
    printf 'ERROR: ARM64 NEON tests require aarch64; detected %s. No make command was run.\n' \
        "${architecture}" >&2
    exit 2
fi

cpu_features="$(
    awk -F ':' '/^Features[[:space:]]*:/ {
        sub(/^[[:space:]]+/, "", $2)
        print $2
        exit
    }' /proc/cpuinfo
)"
if ! printf '%s\n' "${cpu_features}" | grep -qw asimd; then
    printf 'ERROR: /proc/cpuinfo does not report ASIMD; no NEON code was run.\n' \
        >&2
    exit 3
fi

cd -- "${project_root}"
for required_file in Makefile include/sm3.h include/sm3_neon.h \
    src/common/sm3.c src/arm64/sm3_neon.c test/sm3_test.c \
    test/sm3_neon_test.c; do
    if [[ ! -f "${required_file}" ]]; then
        printf 'ERROR: required file is missing: %s\n' "${required_file}" >&2
        exit 1
    fi
done

output_dir="${SM3_RESULTS_DIR:-${project_root}/results/arm64}"
mkdir -p -- "${output_dir}"
output_file="${output_dir}/neon_correctness.txt"
tmp_file="$(mktemp "${output_dir}/.neon_correctness.XXXXXX")"
symbol_file="$(mktemp "${output_dir}/.sm3_neon_nm.XXXXXX")"
core_disassembly_file="$(
    mktemp "${output_dir}/.sm3_compress4_neon_objdump.XXXXXX"
)"

cleanup()
{
    rm -f -- "${tmp_file}" "${symbol_file}" "${core_disassembly_file}"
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
    log "[${label}]"
    printf 'Command:' | tee -a "${tmp_file}"
    printf ' %q' "$@" | tee -a "${tmp_file}"
    printf '\n' | tee -a "${tmp_file}"

    set +e
    "$@" 2>&1 | tee -a "${tmp_file}"
    status=${PIPESTATUS[0]}
    set -e
    last_step_status=${status}

    if ((status == 0)); then
        log "Step result: PASS"
    else
        log "Step result: FAIL (exit status ${status})"
        overall_status=1
    fi
}

git_status_before="$(git status --short)"
cpu_model="$(
    awk -F ':' '/^(model name|Model name|Hardware)[[:space:]]*:/ {
        sub(/^[[:space:]]+/, "", $2)
        print $2
        exit
    }' /proc/cpuinfo
)"
if [[ -z "${cpu_model}" ]] && command -v lscpu >/dev/null 2>&1; then
    cpu_model="$(
        lscpu | awk -F ':' '/^(Model name|型号名称):/ {
            sub(/^[[:space:]]+/, "", $2)
            print $2
            exit
        }'
    )"
fi
if [[ -z "${cpu_model}" ]]; then
    cpu_model="unavailable"
fi

log "SM3 ARM64 NEON Four-Lane Correctness Record"
log "============================================"
log ""
log "[Environment]"
log "Local time: $(date --iso-8601=seconds)"
log "UTC time: $(date --utc --iso-8601=seconds)"
log "uname -a: $(uname -a)"
log "uname -m: ${architecture}"
log "Execution user: $(id -un)"
log "CPU model: ${cpu_model}"
log "CPU Features: ${cpu_features}"
log "aarch64 check: PASS"
log "asimd available: yes"
log "GCC: $(gcc --version | sed -n '1p')"
log "gcc -dumpmachine: $(gcc -dumpmachine)"
log "Make: $(make --version | sed -n '1p')"
log "Git commit: $(git rev-parse HEAD)"
log "Git status --short:"
if [[ -n "${git_status_before}" ]]; then
    printf '%s\n' "${git_status_before}" | tee -a "${tmp_file}"
else
    log "(clean)"
fi

run_step "Clean build tree" make clean
clean_status=${last_step_status}

run_step "Generic correctness tests rebuilt from source" \
    make -B test-generic
generic_status=${last_step_status}

run_step "NEON correctness tests rebuilt from source" \
    make -B test-neon
neon_status=${last_step_status}

run_step "NEON ASan and UBSan tests rebuilt from source" \
    make -B test-neon-sanitize
sanitizer_status=${last_step_status}

log ""
log "[NEON compression core instruction inspection]"
disassembly_status=0
neon_object="build/neon/sm3_neon.o"

if [[ -f "${neon_object}" ]] &&
   command -v nm >/dev/null 2>&1 &&
   command -v objdump >/dev/null 2>&1; then
    log "Command: nm -C ${neon_object}"
    if nm -C "${neon_object}" >"${symbol_file}"; then
        core_symbol="$(
            awk '$2 ~ /^[tT]$/ && $3 ~ /^sm3_compress4_neon/ {
                print $3
                exit
            }' "${symbol_file}"
        )"
    else
        core_symbol=""
        log "NEON object symbol inspection: FAIL"
        disassembly_status=1
    fi

    if [[ -n "${core_symbol}" ]]; then
        log "NEON compression core symbol: ${core_symbol}"
        log "Command: objdump -d --disassemble=${core_symbol} ${neon_object}"
        if ! objdump -d --disassemble="${core_symbol}" \
            "${neon_object}" >"${core_disassembly_file}"; then
            log "NEON compression core disassembly: FAIL"
            disassembly_status=1
        fi
    else
        log "NEON compression core symbol: unavailable"
        disassembly_status=1
    fi

    if grep -Eq '\b(v([0-9]|[12][0-9]|3[01])\.[0-9]+[bhsd]|q([0-9]|[12][0-9]|3[01]))\b' \
        "${core_disassembly_file}"; then
        log "V/Q registers detected in NEON compression core: yes"
    else
        log "V/Q registers detected in NEON compression core: no"
        disassembly_status=1
    fi
    if grep -Eq '\b(add|eor|and|orr|bic|shl|ushr)[[:space:]]+v[0-9]+\.(4s|16b)\b' \
        "${core_disassembly_file}"; then
        log "ASIMD integer instructions detected in NEON compression core: yes"
    else
        log "ASIMD integer instructions detected in NEON compression core: no"
        disassembly_status=1
    fi
    if grep -Eq '\b[wx]([0-9]|[12][0-9]|30)\b' \
        "${core_disassembly_file}"; then
        log "General-purpose registers detected in NEON compression core: yes"
    else
        log "General-purpose registers detected in NEON compression core: no"
        disassembly_status=1
    fi
    if grep -Eq '\bz([0-9]|[12][0-9]|3[01])\.' \
        "${core_disassembly_file}"; then
        log "SVE Z registers detected in NEON compression core: yes"
        disassembly_status=1
    else
        log "SVE Z registers detected in NEON compression core: no"
    fi
    if grep -Eqi '\b(ymm|zmm)[0-9]+\b' "${core_disassembly_file}"; then
        log "x86 YMM/ZMM registers detected in NEON compression core: yes"
        disassembly_status=1
    else
        log "x86 YMM/ZMM registers detected in NEON compression core: no"
    fi
    if grep -Eqi '\b(sm3ss1|sm3tt1|sm3tt2|sm3partw1|sm3partw2)\b' \
        "${core_disassembly_file}"; then
        log "ARM SM3 extension instructions detected: yes"
        disassembly_status=1
    else
        log "ARM SM3 extension instructions detected: no"
    fi
else
    log "Instruction inspection: FAIL (object, nm, or objdump unavailable)"
    disassembly_status=1
fi

if ((disassembly_status == 0)); then
    log "Disassembly checks: PASS"
else
    log "Disassembly checks: FAIL"
    overall_status=1
fi

log ""
log "[Step Exit Status]"
log "Clean build exit status: ${clean_status}"
log "Generic test exit status: ${generic_status}"
log "NEON test exit status: ${neon_status}"
log "NEON sanitizer exit status: ${sanitizer_status}"
log "Disassembly exit status: ${disassembly_status}"

log ""
log "[Overall Conclusion]"
if ((overall_status == 0)); then
    log "Overall Conclusion: PASS"
    log "PASS: generic regression, NEON correctness, sanitizers, and instruction inspection passed."
else
    log "Overall Conclusion: FAIL"
    log "FAIL: one or more required ARM64 NEON checks failed."
fi

chmod 0644 -- "${tmp_file}"
mv -f -- "${tmp_file}" "${output_file}"
trap - EXIT
rm -f -- "${symbol_file}" "${core_disassembly_file}"

exit "${overall_status}"
