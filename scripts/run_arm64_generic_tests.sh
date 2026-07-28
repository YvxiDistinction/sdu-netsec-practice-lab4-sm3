#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

if [[ ! -d "${project_root}/.git" ||
      ! -f "${project_root}/Makefile" ||
      ! -f "${project_root}/test/sm3_test.c" ]]; then
    printf 'ERROR: unable to locate the SM3 project root from %s\n' \
        "${script_dir}" >&2
    exit 1
fi

architecture="$(uname -m)"
if [[ "${architecture}" != "aarch64" ]]; then
    printf 'ERROR: ARM64 generic tests require aarch64; detected %s, not aarch64.\n' \
        "${architecture}" >&2
    exit 1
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

if command -v lscpu >/dev/null 2>&1; then
    cpu_model="$(
        lscpu | awk -F: '
            /^Model name:/ && !found {
                sub(/^[[:space:]]+/, "", $2)
                print $2
                found = 1
            }
        '
    )"
else
    cpu_model="unavailable"
fi
if [[ -z "${cpu_model}" ]]; then
    cpu_model="unavailable"
fi

cpu_features="$(
    awk '
        /^[[:space:]]*Features[[:space:]]*:/ {
            sub(/^[^:]*:[[:space:]]*/, "")
            if (!seen[$0]++) {
                print
            }
        }
    ' /proc/cpuinfo
)"
git_commit="$(git -C "${project_root}" rev-parse HEAD)"
git_status="$(git -C "${project_root}" status --short)"

results_dir_setting="${SM3_RESULTS_DIR:-results/arm64}"
if [[ "${results_dir_setting}" == /* ]]; then
    output_dir="${results_dir_setting}"
else
    output_dir="${project_root}/${results_dir_setting}"
fi
output_file="${output_dir}/generic_correctness.txt"

mkdir -p -- "${output_dir}"
tmp_file="$(mktemp "${output_dir}/.generic_correctness.XXXXXX")"
trap 'rm -f -- "${tmp_file}"' EXIT
cd "${project_root}"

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

    printf 'SM3 ARM64 Generic Correctness Test Record\n'
    printf '=========================================\n'

    printf '\n[Environment]\n'
    printf 'Local time: '
    date --iso-8601=seconds
    printf 'UTC time: '
    date --utc --iso-8601=seconds
    printf 'uname -a: '
    uname -a
    printf 'uname -m: %s\n' "${architecture}"
    printf 'Execution user: %s\n' "$(id -un)"
    printf 'CPU model: %s\n' "${cpu_model}"
    printf 'CPU Features: %s\n' "${cpu_features:-unavailable}"
    printf 'aarch64 check: PASS\n'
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

    run_step 'Clean build tree' make clean
    clean_status=${last_status}
    run_step 'Generic correctness tests' make test-generic
    generic_status=${last_status}
    run_step 'ASan and UBSan correctness tests' make test-generic-sanitize
    sanitizer_status=${last_status}

    printf '\n[Step Exit Status]\n'
    printf 'Clean build exit status: %d\n' "${clean_status}"
    printf 'Generic test exit status: %d\n' "${generic_status}"
    printf 'Sanitizer test exit status: %d\n' "${sanitizer_status}"

    printf '\n[Overall Conclusion]\n'
    if (( clean_status == 0 && generic_status == 0 &&
          sanitizer_status == 0 )); then
        printf 'PASS: ARM64 generic SM3 and sanitizer tests completed successfully.\n'
    else
        printf 'FAIL: one or more required ARM64 generic test steps failed '
        printf '(clean=%d, generic=%d, sanitizer=%d).\n' \
            "${clean_status}" "${generic_status}" "${sanitizer_status}"
    fi

    exit "${overall_status}"
) 2>&1 | tee "${tmp_file}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if (( pipeline_status[1] != 0 )); then
    printf 'ERROR: unable to write ARM64 generic test record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 "${tmp_file}"
mv -f -- "${tmp_file}" "${output_file}"
trap - EXIT
printf '\nSaved ARM64 generic test record to %s\n' "${output_file}"
exit "${pipeline_status[0]}"
