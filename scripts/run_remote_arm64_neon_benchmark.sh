#!/usr/bin/env bash

set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

if [[ ! -d "${project_root}/.git" ||
      ! -f "${project_root}/scripts/run_arm64_neon_benchmark.sh" ]]; then
    printf 'ERROR: unable to locate the SM3 project root from %s\n' \
        "${script_dir}" >&2
    exit 1
fi

if [[ -z "${SM3_ARM64_HOST:-}" ]]; then
    printf '%s\n' \
        'ERROR: SM3_ARM64_HOST is required; no SSH or SCP was attempted.' \
        'Usage:' \
        '  export SM3_ARM64_HOST=<SSH host name or ~/.ssh/config alias>' \
        '  export SM3_ARM64_REPO=<optional absolute remote repository path>' \
        '  export SM3_ARM64_BRANCH=<optional branch; default: main>' \
        '  SM3_BENCH_CPU=0 ./scripts/run_remote_arm64_neon_benchmark.sh' >&2
    exit 2
fi

remote_host="${SM3_ARM64_HOST}"
remote_repo_setting="${SM3_ARM64_REPO:-}"
remote_branch="${SM3_ARM64_BRANCH:-main}"
requested_cpu="${SM3_BENCH_CPU:-0}"
repository_url='https://github.com/YvxiDistinction/sdu-netsec-practice-lab4-sm3.git'
default_repo_marker='__SM3_DEFAULT_REMOTE_REPO__'

if [[ ! "${remote_host}" =~ ^[A-Za-z0-9._@-]+$ ||
      "${remote_host}" == -* ]]; then
    printf 'ERROR: SM3_ARM64_HOST must be an SSH host name or config alias.\n' >&2
    exit 2
fi
if [[ ! "${requested_cpu}" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: SM3_BENCH_CPU must be a non-negative integer.\n' >&2
    exit 2
fi
if [[ "${remote_branch}" == -* ||
      ! "${remote_branch}" =~ ^[A-Za-z0-9._/-]+$ ]] ||
   ! git check-ref-format --branch "${remote_branch}" >/dev/null 2>&1; then
    printf 'ERROR: invalid SM3_ARM64_BRANCH value.\n' >&2
    exit 2
fi
if [[ -n "${remote_repo_setting}" ]]; then
    if [[ ! "${remote_repo_setting}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        printf 'ERROR: SM3_ARM64_REPO must be a safe absolute path.\n' >&2
        exit 2
    fi
    remote_repo_argument="${remote_repo_setting}"
else
    remote_repo_argument="${default_repo_marker}"
fi

cd -- "${project_root}"
local_changes="$(
    git status --porcelain --untracked-files=all -- \
        . \
        ':(exclude)results/arm64/neon_benchmark.txt' \
        ':(exclude)results/arm64/neon_benchmark.csv' \
        ':(exclude)results/arm64/neon_speedup.csv'
)"
if [[ -n "${local_changes}" ]]; then
    printf '%s\n' \
        'ERROR: local worktree contains changes other than ARM64 NEON benchmark results.' \
        'Commit and push the intended benchmark workflow before remote execution:' >&2
    printf '%s\n' "${local_changes}" >&2
    exit 1
fi

local_branch="$(git symbolic-ref --quiet --short HEAD)" || {
    printf 'ERROR: detached local HEAD is not supported.\n' >&2
    exit 1
}
local_commit="$(git rev-parse HEAD)"
if ! git show-ref --verify --quiet \
    "refs/remotes/origin/${remote_branch}"; then
    printf 'ERROR: origin/%s is unavailable locally; fetch it first.\n' \
        "${remote_branch}" >&2
    exit 1
fi
origin_commit="$(git rev-parse "origin/${remote_branch}")"
if [[ "${local_commit}" != "${origin_commit}" ]]; then
    printf 'ERROR: local HEAD is not exactly origin/%s.\n' \
        "${remote_branch}" >&2
    printf 'Local HEAD:  %s\n' "${local_commit}" >&2
    printf 'Origin HEAD: %s\n' "${origin_commit}" >&2
    exit 1
fi

printf 'Local branch: %s\n' "${local_branch}"
printf 'Local commit: %s\n' "${local_commit}"
printf 'Requested logical CPU: %s\n' "${requested_cpu}"

set +e
remote_sync_output="$(
    ssh -o BatchMode=yes -- "${remote_host}" bash -s -- \
        "${remote_repo_argument}" "${remote_branch}" \
        "${repository_url}" "${default_repo_marker}" 2>&1 <<'REMOTE_SYNC'
set -Eeuo pipefail

remote_repo_argument="$1"
remote_branch="$2"
repository_url="$3"
default_repo_marker="$4"

if [[ "${remote_repo_argument}" == "${default_repo_marker}" ]]; then
    remote_repo="${HOME}/work/sdu-netsec-practice-lab4-sm3"
else
    remote_repo="${remote_repo_argument}"
fi
if [[ ! -d "${remote_repo}/.git" ]]; then
    printf 'ERROR: configured remote repository does not exist.\n' >&2
    exit 1
fi

canonical_repo="$(cd -- "${remote_repo}" && pwd -P)"
git_top="$(git -C "${remote_repo}" rev-parse --show-toplevel)"
if [[ "${canonical_repo}" != "${git_top}" ]]; then
    printf 'ERROR: configured remote path is not its Git worktree root.\n' >&2
    exit 1
fi

origin_url="$(git -C "${remote_repo}" remote get-url origin)"
case "${origin_url}" in
    "${repository_url}"|https://github.com/YvxiDistinction/sdu-netsec-practice-lab4-sm3)
        ;;
    *)
        printf 'ERROR: remote repository origin does not match this project.\n' >&2
        exit 1
        ;;
esac

remote_changes="$(
    git -C "${remote_repo}" status --porcelain --untracked-files=all
)"
if [[ -n "${remote_changes}" ]]; then
    printf '%s\n' \
        'ERROR: remote worktree is not clean; no reset or clean was performed.' \
        "${remote_changes}" >&2
    exit 1
fi

git -C "${remote_repo}" fetch origin "${remote_branch}"
if git -C "${remote_repo}" show-ref --verify --quiet \
    "refs/heads/${remote_branch}"; then
    git -C "${remote_repo}" checkout "${remote_branch}"
else
    git -C "${remote_repo}" checkout --track \
        -b "${remote_branch}" "origin/${remote_branch}"
fi
git -C "${remote_repo}" pull --ff-only origin "${remote_branch}"

remote_changes="$(
    git -C "${remote_repo}" status --porcelain --untracked-files=all
)"
if [[ -n "${remote_changes}" ]]; then
    printf 'ERROR: remote worktree changed during synchronization.\n' >&2
    exit 1
fi

remote_commit="$(git -C "${remote_repo}" rev-parse HEAD)"
remote_architecture="$(uname -m)"
if awk '
    /^[[:space:]]*Features[[:space:]]*:/ {
        for (i = 2; i <= NF; ++i) if ($i == "asimd") found = 1
    }
    END {exit(found ? 0 : 1)}
' /proc/cpuinfo; then
    remote_asimd=yes
else
    remote_asimd=no
fi
printf 'SM3_REMOTE_REPO=%s\n' "${remote_repo}"
printf 'SM3_REMOTE_COMMIT=%s\n' "${remote_commit}"
printf 'SM3_REMOTE_ARCH=%s\n' "${remote_architecture}"
printf 'SM3_REMOTE_ASIMD=%s\n' "${remote_asimd}"
REMOTE_SYNC
)"
remote_sync_status=$?
set -e
printf '%s\n' "${remote_sync_output}"
if ((remote_sync_status != 0)); then
    printf 'ERROR: remote repository synchronization failed (status %d).\n' \
        "${remote_sync_status}" >&2
    exit "${remote_sync_status}"
fi

remote_repo="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_REPO=//p' | tail -n 1
)"
remote_commit="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_COMMIT=//p' | tail -n 1
)"
remote_architecture="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_ARCH=//p' | tail -n 1
)"
remote_asimd="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_ASIMD=//p' | tail -n 1
)"
if [[ -z "${remote_repo}" || -z "${remote_commit}" ||
      -z "${remote_architecture}" || -z "${remote_asimd}" ||
      ! "${remote_repo}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
    printf 'ERROR: remote synchronization returned unsafe or incomplete metadata.\n' >&2
    exit 1
fi
if [[ "${remote_commit}" != "${local_commit}" ]]; then
    printf 'ERROR: local and remote commits differ; benchmark was not run.\n' >&2
    exit 1
fi
if [[ "${remote_architecture}" != "aarch64" ||
      "${remote_asimd}" != "yes" ]]; then
    printf 'ERROR: remote host is not an aarch64 ASIMD platform.\n' >&2
    exit 1
fi

printf 'Remote commit: %s\n' "${remote_commit}"
printf 'Remote architecture: %s\n' "${remote_architecture}"
printf 'Remote asimd available: %s\n' "${remote_asimd}"

set +e
remote_benchmark_output="$(
    ssh -o BatchMode=yes -- "${remote_host}" bash -s -- \
        "${remote_repo}" "${requested_cpu}" 2>&1 <<'REMOTE_BENCHMARK'
set -Eeuo pipefail

remote_repo="$1"
requested_cpu="$2"
remote_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sm3-arm64-neon-benchmark.XXXXXX")"
printf 'SM3_REMOTE_TEMP=%s\n' "${remote_tmp}"

set +e
(
    cd -- "${remote_repo}"
    SM3_RESULTS_DIR="${remote_tmp}" \
    SM3_BENCH_CPU="${requested_cpu}" \
        ./scripts/run_arm64_neon_benchmark.sh
) 2>&1 | tee "${remote_tmp}/neon_benchmark_driver.log"
pipeline_status=("${PIPESTATUS[@]}")
set -e
benchmark_script_status="${pipeline_status[0]}"
if [[ ! -f "${remote_tmp}/neon_benchmark.txt" ]]; then
    cp -- "${remote_tmp}/neon_benchmark_driver.log" \
        "${remote_tmp}/neon_benchmark.txt"
fi
printf 'SM3_BENCHMARK_SCRIPT_STATUS=%d\n' "${benchmark_script_status}"
exit 0
REMOTE_BENCHMARK
)"
remote_transport_status=$?
set -e
printf '%s\n' "${remote_benchmark_output}"
if ((remote_transport_status != 0)); then
    printf 'ERROR: remote benchmark transport failed (status %d).\n' \
        "${remote_transport_status}" >&2
    exit "${remote_transport_status}"
fi

remote_tmp="$(
    printf '%s\n' "${remote_benchmark_output}" |
        sed -n 's/^SM3_REMOTE_TEMP=//p' | tail -n 1
)"
benchmark_script_status="$(
    printf '%s\n' "${remote_benchmark_output}" |
        sed -n 's/^SM3_BENCHMARK_SCRIPT_STATUS=//p' | tail -n 1
)"
if [[ -z "${remote_tmp}" ||
      ! "${remote_tmp}" =~ ^/[A-Za-z0-9._/-]+$ ||
      ! "${benchmark_script_status}" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: remote benchmark returned unsafe or incomplete metadata.\n' >&2
    exit 1
fi

output_dir="${project_root}/results/arm64"
mkdir -p -- "${output_dir}"
text_output="${output_dir}/neon_benchmark.txt"
csv_output="${output_dir}/neon_benchmark.csv"
speedup_output="${output_dir}/neon_speedup.csv"
text_tmp="$(mktemp "${output_dir}/.neon_benchmark.XXXXXX")"
csv_tmp="$(mktemp "${output_dir}/.neon_benchmark_csv.XXXXXX")"
speedup_tmp="$(mktemp "${output_dir}/.neon_speedup_csv.XXXXXX")"
trap 'rm -f -- "${text_tmp}" "${csv_tmp}" "${speedup_tmp}"' EXIT

copy_remote_result()
{
    local remote_name="$1"
    local local_tmp="$2"

    set +e
    scp -o BatchMode=yes -- "${remote_host}:${remote_tmp}/${remote_name}" \
        "${local_tmp}"
    local copy_status=$?
    set -e
    return "${copy_status}"
}

if copy_remote_result neon_benchmark.txt "${text_tmp}"; then
    text_scp_status=0
    chmod 0644 -- "${text_tmp}"
    mv -f -- "${text_tmp}" "${text_output}"
else
    text_scp_status=$?
fi
if copy_remote_result neon_benchmark.csv "${csv_tmp}"; then
    csv_scp_status=0
    chmod 0644 -- "${csv_tmp}"
    mv -f -- "${csv_tmp}" "${csv_output}"
else
    csv_scp_status=$?
fi
if copy_remote_result neon_speedup.csv "${speedup_tmp}"; then
    speedup_scp_status=0
    chmod 0644 -- "${speedup_tmp}"
    mv -f -- "${speedup_tmp}" "${speedup_output}"
else
    speedup_scp_status=$?
fi

set +e
ssh -o BatchMode=yes -- "${remote_host}" bash -s -- \
    "${remote_tmp}" <<'REMOTE_CLEANUP'
set -Eeuo pipefail

remote_tmp="$1"
tmp_parent="$(dirname -- "${remote_tmp}")"
tmp_name="$(basename -- "${remote_tmp}")"
allowed_tmp="${TMPDIR:-/tmp}"
allowed_tmp="${allowed_tmp%/}"
if [[ -z "${remote_tmp}" ||
      "${tmp_name}" != sm3-arm64-neon-benchmark.* ||
      ( "${tmp_parent}" != "/tmp" && "${tmp_parent}" != "${allowed_tmp}" ) ||
      ! -d "${remote_tmp}" ]]; then
    printf 'ERROR: refusing to remove an unverified remote temporary directory.\n' >&2
    exit 1
fi
rm -rf -- "${remote_tmp}"
REMOTE_CLEANUP
cleanup_status=$?
set -e

trap - EXIT
rm -f -- "${text_tmp}" "${csv_tmp}" "${speedup_tmp}"
printf 'Remote benchmark script exit status: %s\n' \
    "${benchmark_script_status}"
printf 'TXT SCP exit status: %d\n' "${text_scp_status}"
printf 'Benchmark CSV SCP exit status: %d\n' "${csv_scp_status}"
printf 'Speedup CSV SCP exit status: %d\n' "${speedup_scp_status}"
printf 'Remote cleanup exit status: %d\n' "${cleanup_status}"

if ((benchmark_script_status != 0 || text_scp_status != 0 ||
      csv_scp_status != 0 || speedup_scp_status != 0 ||
      cleanup_status != 0)); then
    printf '%s\n' \
        'ERROR: ARM64 NEON benchmark failed; any retrieved real artifacts were preserved.' >&2
    exit 1
fi

printf 'Local TXT result: %s\n' "${text_output}"
printf 'Local benchmark CSV: %s\n' "${csv_output}"
printf 'Local speedup CSV: %s\n' "${speedup_output}"
printf '%s\n' 'ARM64 NEON paired benchmark collection: PASS'
