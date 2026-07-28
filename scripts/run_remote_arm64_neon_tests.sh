#!/usr/bin/env bash
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"

if [[ ! -d "${project_root}/.git" ||
      ! -f "${project_root}/scripts/run_arm64_neon_tests.sh" ]]; then
    printf 'ERROR: unable to locate the SM3 project root from %s\n' \
        "${script_dir}" >&2
    exit 1
fi

if [[ -z "${SM3_ARM64_HOST:-}" ]]; then
    printf '%s\n' \
        'ERROR: SM3_ARM64_HOST is required; no SSH or SCP command was attempted.' \
        'Usage:' \
        '  export SM3_ARM64_HOST=<SSH host name or ~/.ssh/config alias>' \
        '  export SM3_ARM64_REPO=<optional absolute remote repository path>' \
        '  export SM3_ARM64_BRANCH=<optional branch; default: main>' \
        '  ./scripts/run_remote_arm64_neon_tests.sh' >&2
    exit 2
fi

remote_host="${SM3_ARM64_HOST}"
remote_repo_setting="${SM3_ARM64_REPO:-}"
remote_branch="${SM3_ARM64_BRANCH:-main}"
repository_url='https://github.com/YvxiDistinction/sdu-netsec-practice-lab4-sm3.git'
default_repo_marker='__SM3_DEFAULT_REMOTE_REPO__'

if [[ ! "${remote_host}" =~ ^[A-Za-z0-9._@-]+$ ||
      "${remote_host}" == -* ]]; then
    printf 'ERROR: SM3_ARM64_HOST must be an SSH host name or config alias.\n' >&2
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
        . ':(exclude)results/arm64/neon_correctness.txt'
)"
if [[ -n "${local_changes}" ]]; then
    printf '%s\n' \
        'ERROR: local worktree contains changes other than the ARM64 NEON result.' \
        'Commit and push the intended implementation and scripts first:' >&2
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
    printf 'ERROR: origin/%s is unavailable locally; fetch it before running.\n' \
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

printf 'SM3_REMOTE_REPO=%s\n' "${remote_repo}"
printf 'SM3_REMOTE_COMMIT=%s\n' \
    "$(git -C "${remote_repo}" rev-parse HEAD)"
printf 'SM3_REMOTE_ARCH=%s\n' "$(uname -m)"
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
        sed -n 's/^SM3_REMOTE_REPO=//p' |
        tail -n 1
)"
remote_commit="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_COMMIT=//p' |
        tail -n 1
)"
remote_architecture="$(
    printf '%s\n' "${remote_sync_output}" |
        sed -n 's/^SM3_REMOTE_ARCH=//p' |
        tail -n 1
)"
if [[ -z "${remote_repo}" || -z "${remote_commit}" ||
      -z "${remote_architecture}" ]]; then
    printf 'ERROR: remote synchronization returned incomplete metadata.\n' >&2
    exit 1
fi
if [[ ! "${remote_repo}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
    printf 'ERROR: remote synchronization returned an unsafe repository path.\n' >&2
    exit 1
fi
if [[ "${remote_commit}" != "${local_commit}" ]]; then
    printf 'ERROR: local and remote commits differ; tests were not run.\n' >&2
    exit 1
fi
if [[ "${remote_architecture}" != "aarch64" ]]; then
    printf 'ERROR: remote architecture is %s, not aarch64.\n' \
        "${remote_architecture}" >&2
    exit 1
fi

printf 'Remote commit: %s\n' "${remote_commit}"
printf 'Remote architecture: %s\n' "${remote_architecture}"

set +e
remote_test_output="$(
    ssh -o BatchMode=yes -- "${remote_host}" bash -s -- \
        "${remote_repo}" 2>&1 <<'REMOTE_TEST'
set -Eeuo pipefail

remote_repo="$1"
remote_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sm3-arm64-neon-tests.XXXXXX")"
printf 'SM3_REMOTE_TEMP=%s\n' "${remote_tmp}"

set +e
(
    cd -- "${remote_repo}"
    SM3_RESULTS_DIR="${remote_tmp}" ./scripts/run_arm64_neon_tests.sh
)
test_status=$?
set -e

printf 'SM3_NEON_TEST_STATUS=%d\n' "${test_status}"
exit 0
REMOTE_TEST
)"
remote_test_transport_status=$?
set -e
printf '%s\n' "${remote_test_output}"
if ((remote_test_transport_status != 0)); then
    printf 'ERROR: remote NEON command failed before log retrieval (status %d).\n' \
        "${remote_test_transport_status}" >&2
    exit "${remote_test_transport_status}"
fi

remote_tmp="$(
    printf '%s\n' "${remote_test_output}" |
        sed -n 's/^SM3_REMOTE_TEMP=//p' |
        tail -n 1
)"
test_status="$(
    printf '%s\n' "${remote_test_output}" |
        sed -n 's/^SM3_NEON_TEST_STATUS=//p' |
        tail -n 1
)"
if [[ -z "${remote_tmp}" ||
      ! "${remote_tmp}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
    printf 'ERROR: remote tests returned an unsafe temporary path.\n' >&2
    exit 1
fi
if [[ ! "${test_status}" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: remote tests did not return a valid exit status.\n' >&2
    exit 1
fi

output_dir="${project_root}/results/arm64"
output_file="${output_dir}/neon_correctness.txt"
mkdir -p -- "${output_dir}"
local_tmp="$(mktemp "${output_dir}/.neon_correctness.XXXXXX")"
trap 'rm -f -- "${local_tmp}"' EXIT

set +e
scp_output="$(
    scp -o BatchMode=yes -- \
        "${remote_host}:${remote_tmp}/neon_correctness.txt" \
        "${local_tmp}" 2>&1
)"
scp_status=$?
set -e
if [[ -n "${scp_output}" ]]; then
    printf '%s\n' "${scp_output}"
fi
printf 'SCP exit status: %d\n' "${scp_status}"
if ((scp_status != 0)); then
    printf 'ERROR: failed to retrieve the ARM64 NEON test record.\n' >&2
    exit "${scp_status}"
fi

clean_status="$(
    sed -n 's/^Clean build exit status: //p' "${local_tmp}" | tail -n 1
)"
generic_status="$(
    sed -n 's/^Generic test exit status: //p' "${local_tmp}" | tail -n 1
)"
neon_status="$(
    sed -n 's/^NEON test exit status: //p' "${local_tmp}" | tail -n 1
)"
sanitizer_status="$(
    sed -n 's/^NEON sanitizer exit status: //p' "${local_tmp}" | tail -n 1
)"
disassembly_status="$(
    sed -n 's/^Disassembly exit status: //p' "${local_tmp}" | tail -n 1
)"
for recorded_status in "${clean_status}" "${generic_status}" \
    "${neon_status}" "${sanitizer_status}" "${disassembly_status}"; do
    if [[ ! "${recorded_status}" =~ ^[0-9]+$ ]]; then
        printf 'ERROR: retrieved NEON record has incomplete step statuses.\n' \
            >&2
        exit 1
    fi
done

chmod 0644 -- "${local_tmp}"
mv -f -- "${local_tmp}" "${output_file}"
trap - EXIT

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
      "${tmp_name}" != sm3-arm64-neon-tests.* ||
      ( "${tmp_parent}" != "/tmp" && "${tmp_parent}" != "${allowed_tmp}" ) ||
      ! -d "${remote_tmp}" ]]; then
    printf 'ERROR: refusing to remove an unverified remote temporary directory.\n' \
        >&2
    exit 1
fi
rm -rf -- "${remote_tmp}"
REMOTE_CLEANUP
cleanup_status=$?
set -e
if ((cleanup_status != 0)); then
    printf 'ERROR: result was copied, but remote temporary cleanup failed.\n' >&2
    exit "${cleanup_status}"
fi

printf 'Clean build exit status: %s\n' "${clean_status}"
printf 'Generic test exit status: %s\n' "${generic_status}"
printf 'NEON test exit status: %s\n' "${neon_status}"
printf 'NEON sanitizer exit status: %s\n' "${sanitizer_status}"
printf 'Disassembly exit status: %s\n' "${disassembly_status}"
printf 'Remote test script exit status: %s\n' "${test_status}"
printf 'Local result: %s\n' "${output_file}"

if ((test_status != 0 || clean_status != 0 || generic_status != 0 ||
      neon_status != 0 || sanitizer_status != 0 ||
      disassembly_status != 0)); then
    printf 'ERROR: ARM64 NEON tests failed; the retrieved log was preserved.\n' \
        >&2
    exit 1
fi

printf 'ARM64 NEON correctness collection: PASS\n'
