#!/bin/bash
# Assertion-driven test suite for generate_semver_version.sh
# Verifies nightly CalVer merges, Jira/dev tag filtering, monotonic timestamps, and release tags.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_SCRIPT="${SCRIPT_DIR}/generate_semver_version.sh"

# Clear any inherited GitHub Actions / test environment variables from outer CI runners
unset GITHUB_EVENT_NAME GITHUB_REF_TYPE GITHUB_REF_NAME GITHUB_REF
unset GITHUB_HEAD_REF GITHUB_EVENT_BASE_REF GITHUB_RUN_NUMBER GITHUB_RUN_ATTEMPT BUILD_UTC_EPOCH

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "${TMP_ROOT}"' EXIT

PASS_COUNT=0

assert_eq() {
    local actual="${1}"
    local expected="${2}"
    local msg="${3}"
    if [[ "${actual}" != "${expected}" ]]; then
        echo "FAIL: ${msg}" >&2
        echo "  Expected: '${expected}'" >&2
        echo "  Actual:   '${actual}'" >&2
        exit 1
    fi
    PASS_COUNT=$((PASS_COUNT + 1))
    echo "  PASS: ${msg} -> ${actual}"
}

assert_matches() {
    local actual="${1}"
    local pattern="${2}"
    local msg="${3}"
    if [[ ! "${actual}" =~ ${pattern} ]]; then
        echo "FAIL: ${msg}" >&2
        echo "  Expected regex: '${pattern}'" >&2
        echo "  Actual:         '${actual}'" >&2
        exit 1
    fi
    PASS_COUNT=$((PASS_COUNT + 1))
    echo "  PASS: ${msg} -> ${actual}"
}

assert_dpkg_lt() {
    local older="${1}"
    local newer="${2}"
    local msg="${3}"
    if command -v dpkg >/dev/null 2>&1; then
        if ! dpkg --compare-versions "${older}" lt "${newer}"; then
            echo "FAIL: ${msg} (dpkg --compare-versions '${older}' lt '${newer}' failed)" >&2
            exit 1
        fi
        PASS_COUNT=$((PASS_COUNT + 1))
        echo "  PASS: ${msg} ('${older}' < '${newer}')"
    fi
}

parse_field() {
    local output="${1}"
    local key="${2}"
    echo "${output}" | grep "^${key}=" | cut -d= -f2
}

init_git_repo() {
    local dir="${1}"
    mkdir -p "${dir}"
    git -C "${dir}" init -q -b main
    git -C "${dir}" config user.email "ci@ultimaker.com"
    git -C "${dir}" config user.name "UltiMaker CI"
    echo "initial" > "${dir}/file.txt"
    git -C "${dir}" add file.txt
    git -C "${dir}" commit -q -m "Initial commit"
}

echo "=========================================="
echo "Testing Version Generation Script"
echo "=========================================="
echo ""

# Set up isolated test repository with realistic UltiMaker tag history:
# - v16.3.0-1 and v17.0.0-4 (real official releases)
# - v605.0.1-dev (Jira EMB-605 dev tag, topologically closest!)
# - v3466.0.1 (Jira CES-3466 tag pushed without -dev)
# - v2026.05.13-dev (CalVer dev tag)
# - v12.3390.1-dev (CES-3390 minor-version dev tag)
REPO_POLLUTED="${TMP_ROOT}/repo_polluted"
init_git_repo "${REPO_POLLUTED}"
git -C "${REPO_POLLUTED}" tag "v17.0.0-4"
echo "second" >> "${REPO_POLLUTED}/file.txt"
git -C "${REPO_POLLUTED}" commit -q -am "Second commit"
git -C "${REPO_POLLUTED}" tag "v16.3.0-1"
git -C "${REPO_POLLUTED}" tag "v3466.0.1"
echo "third" >> "${REPO_POLLUTED}/file.txt"
git -C "${REPO_POLLUTED}" commit -q -am "[EMB-605] Ticket commit"
git -C "${REPO_POLLUTED}" tag "v605.0.1-dev"
git -C "${REPO_POLLUTED}" tag "v2026.05.13-dev"
git -C "${REPO_POLLUTED}" tag "v12.3390.1-dev"
HEAD_SHA=$(git -C "${REPO_POLLUTED}" rev-parse --short HEAD)

# Test 1: Nightly merge on main (Option A CalVer + run/attempt + SHA)
echo "Test 1: Master/Main Branch Merge (Nightly CalVer with GHA run/attempt + SHA & local fallback)"
OUTPUT=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_REF_NAME="main" \
    GITHUB_REF="refs/heads/main" \
    GITHUB_RUN_NUMBER="1452" \
    GITHUB_RUN_ATTEMPT="1" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
VER=$(parse_field "${OUTPUT}" "RELEASE_VERSION")
REPO=$(parse_field "${OUTPUT}" "RELEASE_REPO")
assert_eq "${REPO}" "nightly-builds" "Nightly repo tier"
assert_eq "${VER}" "2026.12.15.140045.1452.1+${HEAD_SHA}-merge-main" "Nightly GHA CalVer format"
assert_matches "${VER}" '^.*-merge-main$' "Matches jedi-cookbook *-merge-main wildcard"
assert_dpkg_lt "2026.12.11-merge-main" "${VER}" "Outranks legacy 2026.12.11-merge-main"
assert_dpkg_lt "605.0.2-alpha.0+20261211.main.106b762b1" "${VER}" "Outranks poisoned 605.0.2 SemVer nightly"
assert_dpkg_lt \
    "2026.12.15.140045.1452.1+f8a1234-merge-main" \
    "2026.12.15.140045.1453.1+106b762-merge-main" \
    "Same-second later GHA run (1453) outranks earlier run (1452) regardless of hex SHA"
assert_dpkg_lt \
    "2026.12.15.140045.1452.1+106b762-merge-main" \
    "2026.12.15.140045.1452.2+106b762-merge-main" \
    "Same-second workflow retry attempt (2) outranks attempt (1)"

OUTPUT_LOCAL=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_REF_NAME="main" \
    GITHUB_REF="refs/heads/main" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_LOCAL}" "RELEASE_VERSION")" "2026.12.15.140045+${HEAD_SHA}-merge-main" "Nightly local fallback format (no GITHUB_RUN_NUMBER)"
echo ""

# Test 2: Multi-branch nightly merge (e.g. ultimoco master_d-line & misp-firmware master/s-line)
echo "Test 2: Multi-Branch Nightly Merges (master_d-line & master/s-line)"
OUTPUT_DLINE=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_REF_NAME="master_d-line" \
    GITHUB_REF="refs/heads/master_d-line" \
    GITHUB_RUN_NUMBER="721" \
    GITHUB_RUN_ATTEMPT="1" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_DLINE}" "RELEASE_VERSION")" "2026.12.15.140045.721.1+${HEAD_SHA}-merge-master-d-line" "master_d-line suffix"
assert_eq "$(parse_field "${OUTPUT_DLINE}" "RELEASE_REPO")" "nightly-builds" "master_d-line repo tier"

OUTPUT_SLINE=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_REF_NAME="master/s-line" \
    GITHUB_REF="refs/heads/master/s-line" \
    GITHUB_RUN_NUMBER="722" \
    GITHUB_RUN_ATTEMPT="1" \
    BUILD_UTC_EPOCH="1797346845" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_SLINE}" "RELEASE_VERSION")" "2026.12.15.150045.722.1+${HEAD_SHA}-merge-master-s-line" "master/s-line suffix"
assert_dpkg_lt "2026.12.15.140045.721.1+f8a1234-merge-main" "2026.12.15.150045.722.1+106b762-merge-main" "Same-day afternoon nightly outranks morning nightly"
echo ""

# Test 3: Jira PR / Feature Branch ignores v605.0.1-dev & v3466.0.1 and picks highest release v17.0.0-4 -> 17.0.1
echo "Test 3: Jira Feature Branch Ignores Polluted Tags (v605.0.1-dev, v3466.0.1)"
OUTPUT_PR=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_HEAD_REF="EMB-656-fix-versioning" \
    GITHUB_REF_NAME="EMB-656-fix-versioning" \
    GITHUB_REF="refs/heads/EMB-656-fix-versioning" \
    GITHUB_EVENT_BASE_REF="refs/heads/main" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_PR}" "RELEASE_REPO")" "packages-dev" "Jira PR repo tier"
assert_eq "$(parse_field "${OUTPUT_PR}" "RELEASE_VERSION")" "17.0.1-alpha.20261215140045+emb656.${HEAD_SHA}" "Bumps highest canonical release v17.0.0-4 -> 17.0.1"
echo ""

# Test 4: Same-day PR builds sort monotonically regardless of commit SHA hex letters vs digits
echo "Test 4: Same-Day PR Monotonicity Across Arbitrary Commit SHAs"
assert_dpkg_lt \
    "17.0.1-alpha.20261215100000+emb656.f8a1234" \
    "17.0.1-alpha.20261215160000+emb656.106b762" \
    "16:00 build (numeric SHA 106b762) outranks 10:00 build (alpha SHA f8a1234)"
echo ""

# Test 5: Repository with zero git tags (e.g. eventHandler)
echo "Test 5: Repository With Zero Git Tags"
REPO_UNTAGGED="${TMP_ROOT}/repo_untagged"
init_git_repo "${REPO_UNTAGGED}"
UNTAGGED_SHA=$(git -C "${REPO_UNTAGGED}" rev-parse --short HEAD)
OUTPUT_UNTAGGED=$(
    cd "${REPO_UNTAGGED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_REF_NAME="EMB-608-retention" \
    GITHUB_REF="refs/heads/EMB-608-retention" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_UNTAGGED}" "RELEASE_VERSION")" "0.0.1-alpha.20261215140045+emb608.${UNTAGGED_SHA}" "Untagged repo defaults to 0.0.1"
assert_eq "$(parse_field "${OUTPUT_UNTAGGED}" "RELEASE_REPO")" "packages-dev" "Untagged feature branch repo tier"
echo ""

# Test 6: Non-Jira feature branch
echo "Test 6: Non-Jira Feature Branch"
OUTPUT_FEAT=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_REF_TYPE="branch" \
    GITHUB_HEAD_REF="feature/test" \
    GITHUB_REF_NAME="feature/test" \
    GITHUB_REF="refs/heads/feature/test" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUTPUT_FEAT}" "RELEASE_VERSION")" "17.0.1-alpha.20261215140045+${HEAD_SHA}" "Non-Jira feature branch format"
assert_eq "$(parse_field "${OUTPUT_FEAT}" "RELEASE_REPO")" "packages-dev" "Non-Jira feature branch repo tier"
echo ""

# Test 7: Explicit Tag Pushes (official, alpha, beta, rc, -dev, invalid)
echo "Test 7: Explicit Tag Pushes"
for case_spec in \
    "v1.2.3|1.2.3|packages-released" \
    "v1.2.3-alpha|1.2.3-alpha|packages-dev" \
    "v1.2.3-beta.1|1.2.3-beta.1|packages-dev" \
    "v1.2.3-rc.1|1.2.3-rc.1|packages-dev" \
    "v608.0.0-dev|608.0.0-dev|packages-dev"; do
    IFS='|' read -r tag_name exp_ver exp_repo <<< "${case_spec}"
    OUT_TAG=$(
        cd "${REPO_POLLUTED}"
        GITHUB_EVENT_NAME="push" \
        GITHUB_REF_TYPE="tag" \
        GITHUB_REF_NAME="${tag_name}" \
        GITHUB_REF="refs/tags/${tag_name}" \
        "${VERSION_SCRIPT}"
    )
    assert_eq "$(parse_field "${OUT_TAG}" "RELEASE_VERSION")" "${exp_ver}" "Tag ${tag_name} version"
    assert_eq "$(parse_field "${OUT_TAG}" "RELEASE_REPO")" "${exp_repo}" "Tag ${tag_name} repo"
done

OUT_INVALID_TAG=$(
    cd "${REPO_POLLUTED}"
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_TYPE="tag" \
    GITHUB_REF_NAME="random-tag" \
    GITHUB_REF="refs/tags/random-tag" \
    GITHUB_HEAD_REF="EMB-999-stale-head-ref" \
    BUILD_UTC_EPOCH="1797343245" \
    "${VERSION_SCRIPT}"
)
assert_eq "$(parse_field "${OUT_INVALID_TAG}" "RELEASE_VERSION")" "17.0.1-alpha.20261215140045+${HEAD_SHA}" "Invalid tag fallback ignores stale GITHUB_HEAD_REF"
assert_eq "$(parse_field "${OUT_INVALID_TAG}" "RELEASE_REPO")" "packages-dev" "Invalid tag fallback repo"
echo ""

echo "=========================================="
echo "All ${PASS_COUNT} assertions passed!"
echo "=========================================="
