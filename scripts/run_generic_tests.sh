#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
output_dir="${project_root}/results/x86"
output_file="${output_dir}/generic_correctness.txt"

if [[ ! -f "${project_root}/Makefile" ||
      ! -f "${project_root}/include/sm3.h" ]]; then
    printf 'Unable to locate the SM3 project root from %s\n' "${script_dir}" >&2
    exit 1
fi

mkdir -p "${output_dir}"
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

    printf 'Generic SM3 Correctness Test Record\n'
    printf '===================================\n'
    printf '\n[Environment]\n'
    printf 'Time: '
    date --iso-8601=seconds
    printf 'uname -m: '
    uname -m
    printf 'GCC: '
    gcc --version | sed -n '1p'
    printf 'Git commit: '
    git -c "safe.directory=${project_root}" rev-parse HEAD
    printf '%s\n' 'Git status --short:'
    git -c "safe.directory=${project_root}" status --short

    run_step 'Clean build tree' make clean
    clean_status=${last_status}
    run_step 'Generic correctness tests' make test-generic
    generic_status=${last_status}
    run_step 'ASan and UBSan correctness tests' make test-generic-sanitize
    sanitizer_status=${last_status}

    printf '\n[Overall Conclusion]\n'
    if (( clean_status == 0 && generic_status == 0 && sanitizer_status == 0 )); then
        printf 'PASS: generic SM3 tests and sanitizer tests completed successfully.\n'
    else
        printf 'FAIL: one or more required steps failed '
        printf '(clean=%d, generic=%d, sanitizer=%d).\n' \
            "${clean_status}" "${generic_status}" "${sanitizer_status}"
    fi

    exit "${overall_status}"
) 2>&1 | tee "${tmp_file}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if (( pipeline_status[1] != 0 )); then
    printf 'Failed to write the correctness record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi

chmod 0644 "${tmp_file}"
mv -f -- "${tmp_file}" "${output_file}"
trap - EXIT
printf '\nSaved correctness record to %s\n' "${output_file}"
exit "${pipeline_status[0]}"
