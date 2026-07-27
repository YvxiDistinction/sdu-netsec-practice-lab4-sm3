#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
output_dir="${project_root}/results/x86"
output_file="${output_dir}/environment.txt"

mkdir -p "${output_dir}"
tmp_file="$(mktemp "${output_dir}/.environment.XXXXXX")"
trap 'rm -f -- "${tmp_file}"' EXIT

print_version() {
    local command_name="$1"

    if command -v "${command_name}" >/dev/null 2>&1; then
        "${command_name}" --version 2>&1 | sed -n '1p' || true
    else
        printf '%s: not installed or not in PATH\n' "${command_name}"
    fi
}

has_cpu_flag() {
    local flag="$1"

    [[ " ${cpu_flags} " == *" ${flag} "* ]]
}

{
    printf 'SM3 x86 Platform Environment\n'
    printf '============================\n'

    printf '\n[Collection Time]\n'
    printf 'Local time: '
    date --iso-8601=seconds
    printf 'UTC time:   '
    date --utc --iso-8601=seconds

    printf '\n[Kernel and Architecture]\n'
    printf 'uname -a: '
    uname -a
    printf 'uname -m: '
    uname -m

    printf '\n[WSL and Linux Distribution]\n'
    if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
        if grep -qi wsl2 /proc/version 2>/dev/null ||
            grep -qi microsoft-standard /proc/sys/kernel/osrelease 2>/dev/null; then
            printf 'WSL detected: yes (WSL2)\n'
        else
            printf 'WSL detected: yes\n'
        fi
    else
        printf 'WSL detected: no\n'
    fi
    printf 'WSL_DISTRO_NAME: %s\n' "${WSL_DISTRO_NAME:-not set}"
    if [[ -r /etc/os-release ]]; then
        printf '%s\n' '--- /etc/os-release ---'
        sed -n '1,120p' /etc/os-release
    else
        printf '/etc/os-release: unavailable\n'
    fi
    if [[ -r /proc/version ]]; then
        printf '%s\n' '--- /proc/version ---'
        sed -n '1p' /proc/version
    fi

    printf '\n[CPU Summary from lscpu]\n'
    if command -v lscpu >/dev/null 2>&1; then
        LC_ALL=C lscpu |
            grep -E '^(Architecture|CPU\(s\)|Model name):' || true
    else
        printf 'lscpu: not installed or not in PATH\n'
    fi

    printf '\n[CPU Instruction Set Flags from /proc/cpuinfo]\n'
    cpu_flags="$(awk -F ': ' '/^flags[[:space:]]*:/{print $2; exit}' /proc/cpuinfo)"
    if [[ -z "${cpu_flags}" ]]; then
        printf 'CPU flags: unavailable\n'
    fi
    for flag in avx avx2 avx512f; do
        if has_cpu_flag "${flag}"; then
            printf '%-8s: supported\n' "${flag}"
        else
            printf '%-8s: not supported\n' "${flag}"
        fi
    done

    printf '\n[Toolchain]\n'
    printf 'gcc:  '
    print_version gcc
    printf 'g++:  '
    print_version g++
    printf 'gcc target: '
    if command -v gcc >/dev/null 2>&1; then
        gcc -dumpmachine 2>&1 || true
    else
        printf 'unavailable\n'
    fi
    printf 'make: '
    print_version make
    printf 'git:  '
    print_version git

    printf '\n[Performance Tool]\n'
    if command -v perf >/dev/null 2>&1; then
        printf 'perf installed: yes\n'
        printf 'perf: '
        perf --version 2>&1 || true
    else
        printf 'perf installed: no (not in PATH)\n'
    fi

    printf '\n[Git Revision]\n'
    printf 'Commit: '
    if command -v git >/dev/null 2>&1 &&
        git -c "safe.directory=${project_root}" -C "${project_root}" rev-parse HEAD 2>/dev/null; then
        :
    else
        printf 'unavailable\n'
    fi

    printf '\n[Platform Conclusion]\n'
    if [[ "$(uname -m)" == "x86_64" ]]; then
        printf 'x86_64 environment: yes\n'
    else
        printf 'x86_64 environment: no\n'
    fi
    if has_cpu_flag avx2; then
        printf 'AVX2 available: yes\n'
    else
        printf 'AVX2 available: no\n'
    fi
    if has_cpu_flag avx512f; then
        printf 'AVX-512F available: yes\n'
    else
        printf 'AVX-512F available: no\n'
    fi
    if has_cpu_flag avx2 && ! has_cpu_flag avx512f; then
        printf 'Planned x86 SIMD target: AVX2\n'
    elif has_cpu_flag avx512f; then
        printf 'Planned x86 SIMD target: decide from experiment requirements\n'
    else
        printf 'Planned x86 SIMD target: unavailable on this CPU\n'
    fi
} 2>&1 | tee "${tmp_file}"

chmod 0644 "${tmp_file}"
mv -- "${tmp_file}" "${output_file}"
trap - EXIT
printf '\nSaved environment report to %s\n' "${output_file}"
