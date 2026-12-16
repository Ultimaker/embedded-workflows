#!/bin/bash
# Generate package versions for UltiMaker firmware CI/CD builds
# Usage: generate_semver_version.sh
#
# Versioning strategy:
# - Nightly branch merges (main/master/stable*):
#     CalVer + UTC timestamp + run/attempt + SHA:
#     YYYY.MM.DD.HHMMSS[.<run_number>.<run_attempt>]+<sha>-merge-<branch_suffix>
#     Preserves jedi-cookbook *-merge-<branch> wildcards, multi-branch isolation,
#     on-printer commit traceability, immutable GAR collision safety, and strict
#     monotonic ordering in Debian APT (GAR) and Cloudsmith.
# - Official & prerelease git tags (vX.Y.Z, vX.Y.Z-alpha.N, vX.Y.Z-beta.N, vX.Y.Z-rc.N, vX.Y.Z-dev):
#     Exact tag version (without leading 'v').
# - Pull requests, feature/Jira branches, and invalid tag fallbacks:
#     SemVer 2.0: X.Y.Z-alpha.YYYYMMDDHHMMSS+[jira.]sha
#     Base version X.Y.Z is bumped from the highest reachable canonical release tag
#     (ignoring *-dev and historical Jira/CalVer tags with major > 99 or minor > 999).
#     Placing UTC timestamp in -alpha.<ts> guarantees monotonic ordering across
#     same-day builds in both SemVer 2.0 and dpkg --compare-versions.
#
# Environment variables:
#   GITHUB_EVENT_NAME     - Type of GitHub event (push, pull_request, etc.)
#   GITHUB_REF_TYPE       - Type of ref (tag, branch)
#   GITHUB_REF_NAME       - Name of the ref (tag name or branch name)
#   GITHUB_REF            - Full ref (refs/heads/main, refs/tags/v1.0.0)
#   GITHUB_HEAD_REF       - Source branch name on pull_request events
#   GITHUB_EVENT_BASE_REF - Base ref for pull requests
#   MASTER_BRANCH_LIST    - Space-separated list of master branch prefixes
#   JIRA_PROJECT_LIST     - Space-separated list of Jira project keys
#   MAX_RELEASE_MAJOR     - Max major version for base release tag auto-detection (default: 99)
#   MAX_RELEASE_MINOR     - Max minor version for base release tag auto-detection (default: 999)
#   BUILD_UTC_EPOCH       - Optional Unix epoch override for deterministic testing
#
# Outputs (printed to stdout in key=value format):
#   RELEASE_VERSION=<version>
#   RELEASE_REPO=<nightly-builds|packages-dev|packages-released>

set -euo pipefail

# Default values
MASTER_BRANCH_LIST="${MASTER_BRANCH_LIST:-main master stable}"
JIRA_PROJECT_LIST="${JIRA_PROJECT_LIST:-EMB CES SEM PPM}"
MAX_RELEASE_MAJOR="${MAX_RELEASE_MAJOR:-99}"
MAX_RELEASE_MINOR="${MAX_RELEASE_MINOR:-999}"

# Regex to match an explicit SemVer tag push (anchored so unknown prereleases like v1.2.3-preview.1 never match as v1.2.3)
# Examples: v1.2.3, v1.2.3-alpha, v1.2.3-beta.1, v1.2.3-rc.2, v1.2.3-dev
VERSION_REGEX='^v[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,9}(-(alpha|beta|rc|dev)(\.?[0-9]+)?)?$'

# Regex for canonical release/prerelease git tags eligible as auto-detected SemVer base versions.
# Matches vX.Y.Z, vX.Y.Z-N (Debian revision releases like v17.0.0-4), and vX.Y.Z-(alpha|beta|rc)[.N][+meta].
# Excludes *-dev tags so historical Jira-ticket dev tags (e.g. v605.0.1-dev) never pollute base versions.
BASE_TAG_REGEX='^v([0-9]+)\.([0-9]+)\.([0-9]+)(-([0-9]+|(alpha|beta|rc)(\.[0-9]+)?))?(\+[0-9A-Za-z.-]+)?$'

# Format UTC timestamp using optional BUILD_UTC_EPOCH override for deterministic testing
format_utc_date() {
    local fmt="${1}"
    if [[ -n "${BUILD_UTC_EPOCH:-}" ]]; then
        date -u -d "@${BUILD_UTC_EPOCH}" "+${fmt}"
    else
        date -u "+${fmt}"
    fi
}

# Find the highest canonical release tag reachable from HEAD and bump its patch version.
# Returns version in format: major.minor.patch
get_bumped_version() {
    local best_major=0
    local best_minor=0
    local best_patch=0
    local best_tag=""
    local tag major minor patch

    while IFS= read -r tag; do
        [[ -z "${tag}" ]] && continue
        if [[ "${tag}" =~ ${BASE_TAG_REGEX} ]]; then
            major=$((10#${BASH_REMATCH[1]}))
            minor=$((10#${BASH_REMATCH[2]}))
            patch=$((10#${BASH_REMATCH[3]}))

            # Exclude historical Jira-ticket / CalVer tags (e.g. v3466.0.1, v2026.05.13, v12.3390.1)
            if (( major > MAX_RELEASE_MAJOR || minor > MAX_RELEASE_MINOR )); then
                continue
            fi

            if [[ -z "${best_tag}" ]] || \
               (( major > best_major )) || \
               (( major == best_major && minor > best_minor )) || \
               (( major == best_major && minor == best_minor && patch > best_patch )); then
                best_major="${major}"
                best_minor="${minor}"
                best_patch="${patch}"
                best_tag="${tag}"
            fi
        fi
    done < <(git tag --merged HEAD 2>/dev/null || true)

    if [[ -z "${best_tag}" ]]; then
        best_tag="v0.0.0"
    fi
    echo "Latest reachable release tag: ${best_tag}" >&2

    # Bump patch version
    best_patch=$((best_patch + 1))

    echo "${best_major}.${best_minor}.${best_patch}"
}

# Main logic
main() {
    echo "=== SemVer Version Generator ===" >&2
    echo "GITHUB_REF: ${GITHUB_REF:-<not set>}" >&2
    echo "GITHUB_REF_NAME: ${GITHUB_REF_NAME:-<not set>}" >&2
    echo "GITHUB_REF_TYPE: ${GITHUB_REF_TYPE:-<not set>}" >&2
    echo "GITHUB_EVENT_NAME: ${GITHUB_EVENT_NAME:-<not set>}" >&2

    # Get short commit SHA for build metadata
    COMMIT_SHA=$(git rev-parse --short HEAD)
    echo "COMMIT_SHA: ${COMMIT_SHA}" >&2

    # Determine current branch for master branch detection
    if [[ "${GITHUB_REF_TYPE:-branch}" == "branch" ]]; then
        CURRENT_BRANCH_REF="${GITHUB_REF:-refs/heads/main}"
    else
        CURRENT_BRANCH_REF="${GITHUB_EVENT_BASE_REF:-refs/heads/main}"
    fi

    # Check if this is a commit/tag in a master branch (e.g. main, master, master/s-line, master_d-line, stable)
    IS_MASTER_BRANCH="no"
    CURRENT_BRANCH="${CURRENT_BRANCH_REF##refs/heads/}"
    for master_branch in ${MASTER_BRANCH_LIST}; do
        if [[ "${CURRENT_BRANCH}" == "${master_branch}"* ]]; then
            IS_MASTER_BRANCH="yes"
            break
        fi
    done
    echo "CURRENT_BRANCH: ${CURRENT_BRANCH}" >&2
    echo "IS_MASTER_BRANCH: ${IS_MASTER_BRANCH}" >&2

    # Check what triggered this action: A Pull Request, a tag push or branch push
    TRIGGER="pull_request"
    if [[ "${GITHUB_EVENT_NAME:-pull_request}" == "push" ]]; then
        if [[ "${GITHUB_REF_TYPE:-branch}" == "tag" ]]; then
            TRIGGER="tag"
        else
            TRIGGER="branch"
        fi
    fi
    echo "TRIGGER: ${TRIGGER}" >&2

    RELEASE_VERSION=""
    RELEASE_REPO="packages-dev"  # Default to packages-dev, always release at minimum here

    if [[ "${TRIGGER}" == "branch" && "${IS_MASTER_BRANCH}" == "yes" ]]; then
        echo "This is a merge to master, generating CalVer nightly build version" >&2

        # Sanitize branch name following Debian package version rules and jedi-cookbook *-merge-<branch> conventions:
        # lowercase letters, numbers, '.', '+', and '-'; convert '/' and '_' to '-'
        RAW_BRANCH="${GITHUB_REF_NAME:-${CURRENT_BRANCH}}"
        BRANCH_SUFFIX="${RAW_BRANCH,,}"
        BRANCH_SUFFIX="${BRANCH_SUFFIX//[^0-9a-z+.-]/-}"

        # CalVer + UTC timestamp + CI run/attempt + commit SHA before -merge-<branch>:
        # GHA:   YYYY.MM.DD.HHMMSS.<run_number>.<run_attempt>+<sha>-merge-<branch>
        # Local: YYYY.MM.DD.HHMMSS+<sha>-merge-<branch>
        BUILD_TS_NIGHTLY=$(format_utc_date "%Y.%m.%d.%H%M%S")
        if [[ "${GITHUB_RUN_NUMBER:-}" =~ ^[0-9]+$ ]]; then
            RUN_ATTEMPT="${GITHUB_RUN_ATTEMPT:-1}"
            if [[ ! "${RUN_ATTEMPT}" =~ ^[0-9]+$ ]]; then
                RUN_ATTEMPT="1"
            fi
            NIGHTLY_DISCRIMINATOR=".${GITHUB_RUN_NUMBER}.${RUN_ATTEMPT}+${COMMIT_SHA}"
        else
            NIGHTLY_DISCRIMINATOR="+${COMMIT_SHA}"
        fi
        RELEASE_REPO="nightly-builds"
        RELEASE_VERSION="${BUILD_TS_NIGHTLY}${NIGHTLY_DISCRIMINATOR}-merge-${BRANCH_SUFFIX}"

        echo "Nightly build version: '${RELEASE_VERSION}'" >&2

    elif [[ "${TRIGGER}" == "tag" ]]; then
        echo "This is a tag push, lets parse the tag >${GITHUB_REF_NAME:-}< and check if we should release" >&2
        VERSION=$(echo "${GITHUB_REF_NAME:-}" | grep -o -E -e "${VERSION_REGEX}") || true
        RELEASE_VERSION="${VERSION#v}"

        if [[ -z "${RELEASE_VERSION}" ]]; then
            echo "Failed to parse the tag, it does not follow the standard" >&2
            # Fall through to generate version from git tags
        elif [[ "${RELEASE_VERSION}" =~ (alpha|beta|rc|dev) ]]; then
            echo "Success, this is a pre-release (alpha/beta/rc/dev)" >&2
            RELEASE_REPO="packages-dev"
        else
            echo "Success, this is an official release" >&2
            RELEASE_REPO="packages-released"
        fi
    fi

    # If no valid version yet, generate SemVer 2.0 version from canonical release tags:
    # Format: major.minor.patch-alpha.YYYYMMDDHHMMSS+[jira.]sha
    if [[ -z "${RELEASE_VERSION}" ]]; then
        echo "Generating version from git tags following SemVer 2.0" >&2
        BASE_VERSION=$(get_bumped_version)
        BUILD_TS=$(format_utc_date "%Y%m%d%H%M%S")
        if [[ "${TRIGGER}" == "pull_request" && -n "${GITHUB_HEAD_REF:-}" ]]; then
            DEV_BRANCH="${GITHUB_HEAD_REF}"
        elif [[ "${TRIGGER}" == "branch" ]]; then
            DEV_BRANCH="${CURRENT_BRANCH}"
        else
            DEV_BRANCH=""
        fi
        JIRA_PROJECTS_REGEX="${JIRA_PROJECT_LIST// /|}"
        if [[ "${DEV_BRANCH}" =~ (^|/)(${JIRA_PROJECTS_REGEX})[-_]([0-9]+) ]]; then
            JIRA_META="${BASH_REMATCH[2],,}${BASH_REMATCH[3]}"
            RELEASE_VERSION="${BASE_VERSION}-alpha.${BUILD_TS}+${JIRA_META}.${COMMIT_SHA}"
        else
            RELEASE_VERSION="${BASE_VERSION}-alpha.${BUILD_TS}+${COMMIT_SHA}"
        fi
        echo "Generated version: ${RELEASE_VERSION}" >&2
    fi

    echo "RELEASE_VERSION: ${RELEASE_VERSION}" >&2
    echo "RELEASE_REPO: ${RELEASE_REPO}" >&2

    # Output in format that can be sourced or parsed
    echo "RELEASE_VERSION=${RELEASE_VERSION}"
    echo "RELEASE_REPO=${RELEASE_REPO}"
}

# Run main function
main "$@"
