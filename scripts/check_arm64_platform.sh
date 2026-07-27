#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

if [[ ! -d "${project_root}/.git" ||
      ! -f "${project_root}/README.md" ]]; then
    printf 'ERROR: unable to locate the SM3 project root from %s\n' \
        "${script_dir}" >&2
    exit 1
fi

architecture="$(uname -m)"
if [[ "${architecture}" != "aarch64" ]]; then
    printf 'ERROR: ARM64 platform check requires aarch64; detected %s, not aarch64.\n' \
        "${architecture}" >&2
    exit 1
fi

git_commit="$(git -C "${project_root}" rev-parse HEAD)"
git_status="$(git -C "${project_root}" status --short)"

results_dir_setting="${SM3_RESULTS_DIR:-results/arm64}"
if [[ "${results_dir_setting}" == /* ]]; then
    output_dir="${results_dir_setting}"
else
    output_dir="${project_root}/${results_dir_setting}"
fi
output_file="${output_dir}/environment.txt"

mkdir -p -- "${output_dir}"
tmp_file="$(mktemp "${output_dir}/.environment.XXXXXX")"
trap 'rm -f -- "${tmp_file}"' EXIT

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
    gcc_machine="$(gcc -dumpmachine 2>&1 || true)"
else
    gcc_machine="unavailable"
fi

if [[ "${gcc_machine}" == aarch64* ]] &&
   command -v make >/dev/null 2>&1; then
    generic_suitable="yes"
else
    generic_suitable="no"
fi

if [[ "${generic_suitable}" == "yes" &&
      "${asimd_available}" == "yes" ]]; then
    neon_suitable="yes"
    platform_status=0
else
    neon_suitable="no"
    platform_status=1
fi

command_first_line() {
    local label="$1"
    shift
    local command_output

    if ! command -v "$1" >/dev/null 2>&1; then
        printf '%s: not installed\n' "${label}"
        return
    fi

    command_output="$("$@" 2>&1 || true)"
    printf '%s: %s\n' "${label}" "${command_output%%$'\n'*}"
}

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

if command -v lscpu >/dev/null 2>&1; then
    lscpu_output="$(lscpu 2>&1 || true)"
else
    lscpu_output="lscpu: not installed"
fi

set +e
{
    printf 'SM3 ARM64 Platform Environment\n'
    printf '==============================\n'

    printf '\n[Execution Context]\n'
    printf 'Local time: '
    date --iso-8601=seconds
    printf 'UTC time: '
    date --utc --iso-8601=seconds
    printf 'Execution user: %s\n' "$(id -un)"
    printf 'Repository path: %s\n' "${project_root}"
    printf 'Git commit: %s\n' "${git_commit}"
    printf '%s\n' 'Git status --short:'
    if [[ -n "${git_status}" ]]; then
        printf '%s\n' "${git_status}"
    else
        printf '(clean)\n'
    fi

    printf '\n[Kernel and Distribution]\n'
    printf 'uname -a: '
    uname -a
    printf 'uname -m: %s\n' "${architecture}"
    if [[ -r /etc/os-release ]]; then
        cat /etc/os-release
    else
        printf '/etc/os-release: unavailable\n'
    fi

    printf '\n[CPU Summary]\n'
    printf '%s\n' "${lscpu_output}"

    printf '\n[CPU Model, Count, and Topology]\n'
    printf '%s\n' "${lscpu_output}" |
        awk -F: '
            /^(Architecture|CPU op-mode\(s\)|Byte Order|CPU\(s\)|On-line CPU\(s\) list|Model name|Thread\(s\) per core|Core\(s\) per socket|Socket\(s\)|NUMA node\(s\)|NUMA node[0-9]+ CPU\(s\))/ {
                sub(/^[[:space:]]+/, "", $2)
                printf "%s: %s\n", $1, $2
            }
        '

    printf '\n[/proc/cpuinfo Features]\n'
    if [[ -n "${cpu_features}" ]]; then
        printf '%s\n' "${cpu_features}"
    else
        printf 'Features field: unavailable\n'
    fi
    printf 'Exact asimd token detected: %s\n' "${asimd_available}"

    printf '\n[Toolchain and Utilities]\n'
    command_first_line 'gcc' gcc --version
    command_first_line 'g++' g++ --version
    printf 'gcc -dumpmachine: %s\n' "${gcc_machine}"
    command_first_line 'make' make --version
    command_first_line 'git' git --version
    command_first_line 'objdump' objdump --version
    if command -v taskset >/dev/null 2>&1; then
        printf 'taskset available: yes (%s)\n' "$(command -v taskset)"
        command_first_line 'taskset version' taskset --version
    else
        printf 'taskset available: no\n'
    fi
    if command -v perf >/dev/null 2>&1; then
        printf 'perf installed: yes\n'
        command_first_line 'perf' perf --version
    else
        printf 'perf installed: no\n'
    fi

    printf '\n[Platform Conclusion]\n'
    printf 'aarch64 environment: yes\n'
    printf 'ARM Advanced SIMD/NEON available: %s\n' "${asimd_available}"
    printf 'suitable for ARM64 generic tests: %s\n' "${generic_suitable}"
    printf 'suitable for NEON implementation tests: %s\n' "${neon_suitable}"
    if (( platform_status == 0 )); then
        printf 'Overall platform check: PASS\n'
    else
        printf 'Overall platform check: FAIL\n'
    fi
} 2>&1 | tee "${tmp_file}"
pipeline_status=("${PIPESTATUS[@]}")
set -e

if (( pipeline_status[1] != 0 )); then
    printf 'ERROR: unable to write ARM64 environment record (tee status %d).\n' \
        "${pipeline_status[1]}" >&2
    exit "${pipeline_status[1]}"
fi
if (( pipeline_status[0] != 0 )); then
    printf 'ERROR: environment collection failed (status %d).\n' \
        "${pipeline_status[0]}" >&2
    exit "${pipeline_status[0]}"
fi

chmod 0644 "${tmp_file}"
mv -f -- "${tmp_file}" "${output_file}"
trap - EXIT
printf '\nSaved ARM64 environment record to %s\n' "${output_file}"
exit "${platform_status}"
