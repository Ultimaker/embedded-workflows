# Package Version Generation Scripts

This directory contains scripts for generating Debian- and SemVer 2.0-compliant package version numbers based on git history and GitHub Actions workflow context.

## Versioning Overview

UltiMaker firmware builds use two complementary versioning schemes tailored to each repository tier:

1. **Nightly Branch Merges (`nightly-builds`) — CalVer + UTC Timestamp + Run/Attempt + SHA (`YYYY.MM.DD.HHMMSS[.<run>.<attempt>]+<sha>-merge-<branch>`):**
   - Example (GitHub Actions): `2026.12.15.140045.1452.1+cd18e04-merge-main`, `2026.12.15.140045.721.1+cd18e04-merge-master-d-line`
   - Example (Local fallback): `2026.12.15.140045+cd18e04-merge-main`
   - Preserves compatibility with `jedi-cookbook` nightly and feature recipe wildcards (`*-merge-main`, `*-merge-master-d-line`, `*-merge-master-s-line`, etc.) and multi-branch repository isolation with zero recipe changes.
   - Guarantees strict chronological ordering across days, same-day merges, and even sub-second concurrent merges (`GITHUB_RUN_NUMBER`) or reruns (`GITHUB_RUN_ATTEMPT`) in Google Artifact Registry (`dpkg --compare-versions`) and Cloudsmith, while keeping the commit SHA visible in `dpkg -l` on printers.
   - Immune to missing or historical Jira-numbered git tags.

2. **Releases, Prereleases, and Feature/PR Builds (`packages-released` / `packages-dev`) — [Semantic Versioning 2.0](https://semver.org/):**
   - Official release tags (`v1.2.3`) → `1.2.3` (`packages-released`)
   - Explicit prerelease/dev tags (`v1.2.3-alpha.1`, `v1.2.3-beta.1`, `v1.2.3-rc.1`, `v608.0.0-dev`) → `1.2.3-alpha.1`, etc. (`packages-dev`)
   - Pull requests & feature/Jira branches → `X.Y.Z-alpha.YYYYMMDDHHMMSS+[jira.]sha` (`packages-dev`)

---

## Understanding the SemVer 2.0 Format (`packages-dev` & `packages-released`)

```text
major.minor.patch-prerelease+build_metadata
```

- **Core Version (`major.minor.patch`)**:
  - Automatically computed for untagged dev builds by finding the **highest canonical release tag** reachable from `HEAD` and bumping `patch + 1` (defaulting to `0.0.1` when no release tag exists).
  - **Tag Pollution Guard**: Auto-detection ignores all `*-dev` tags (e.g. `v605.0.1-dev`) and historical Jira-ticket / CalVer tags where `major > 99` or `minor > 999` (e.g. `v3466.0.1`, `v2026.05.13-dev`, `v12.3390.1-dev`).
- **Prerelease (`-alpha.YYYYMMDDHHMMSS`, `-beta.N`, `-rc.N`)**:
  - Placing the 14-digit UTC timestamp inside `-alpha.<YYYYMMDDHHMMSS>` ensures multiple builds on the same branch sort strictly chronologically in **both** SemVer 2.0 (which ignores `+build_metadata`) and Debian `dpkg --compare-versions` (avoiding fallback comparisons on random hex commit SHAs).
- **Build Metadata (`+emb656.abc1234` or `+abc1234`)**:
  - Encodes the lowercase Jira ticket key (when the branch matches `EMB`, `CES`, `SEM`, or `PPM`) and short commit SHA for `jedi-build` QA recipe resolution (`prepare_qa_recipes.py`) and audit traceability.

---

## Version Generation Matrix

| Trigger | Condition | Version Format | Example | Repository Tier |
|---------|-----------|----------------|---------|-----------------|
| Push | Master/main/stable branch (`main`, `master*`, `stable*`) | `YYYY.MM.DD.HHMMSS[.<run>.<attempt>]+<sha>-merge-<branch>` | `2026.12.15.140045.1452.1+cd18e04-merge-main` | `nightly-builds` |
| Pull Request / Push | Jira feature branch (`EMB-656-...`) | `X.Y.Z-alpha.YYYYMMDDHHMMSS+<jira>.<sha>` | `17.0.1-alpha.20261215140045+emb656.cd18e04` | `packages-dev` |
| Pull Request / Push | Non-Jira feature branch (`feature/...`) | `X.Y.Z-alpha.YYYYMMDDHHMMSS+<sha>` | `17.0.1-alpha.20261215140045+cd18e04` | `packages-dev` |
| Tag | `vX.Y.Z-alpha[.N]` / `vX.Y.Z-beta[.N]` / `vX.Y.Z-rc.N` / `vX.Y.Z-dev` | `X.Y.Z-<prerelease>` | `1.3.0-rc.1` | `packages-dev` |
| Tag | `vX.Y.Z` | `X.Y.Z` | `1.3.0` | `packages-released` |
| Invalid tag | Any non-standard tag | `X.Y.Z-alpha.YYYYMMDDHHMMSS+<sha>` | `17.0.1-alpha.20261215140045+cd18e04` | `packages-dev` |

Combined with `TARGET_DISTRO` (e.g. `bookworm`, `buster`, `bullseye`), `release_pkg.yml` publishes to `${RELEASE_REPO}-${TARGET_DISTRO}` in Google Artifact Registry (e.g. `nightly-builds-bookworm`, `packages-dev-bookworm`, `packages-released-bookworm`).

---

## Environment Variables

Required in GitHub Actions:
- `GITHUB_EVENT_NAME` — GitHub event (`push`, `pull_request`, etc.)
- `GITHUB_REF_TYPE` — Ref type (`tag` or `branch`)
- `GITHUB_REF_NAME` — Short ref name (branch or tag name)
- `GITHUB_REF` — Full ref (`refs/heads/main`, `refs/tags/v1.0.0`)
- `GITHUB_HEAD_REF` — Source branch name for `pull_request` events
- `GITHUB_EVENT_BASE_REF` — Target base ref for `pull_request` events
- `GITHUB_RUN_NUMBER` — Monotonic workflow run counter (included on nightly builds when set)
- `GITHUB_RUN_ATTEMPT` — Monotonic workflow retry counter (defaults to `1` when `GITHUB_RUN_NUMBER` is set)

Optional configuration:
- `MASTER_BRANCH_LIST` — Space-separated list of master branch prefixes (default: `"main master stable"`)
- `JIRA_PROJECT_LIST` — Space-separated list of Jira project prefixes (default: `"EMB CES SEM PPM"`)
- `MAX_RELEASE_MAJOR` — Maximum major version accepted when auto-detecting base release tags (default: `99`)
- `MAX_RELEASE_MINOR` — Maximum minor version accepted when auto-detecting base release tags (default: `999`)
- `BUILD_UTC_EPOCH` — Optional Unix timestamp override for deterministic unit testing

---

## Local Testing

Run the assertion-based test suite in `scripts/test_generate_semver_version.sh`:

```bash
./scripts/test_generate_semver_version.sh
```

The test suite spins up isolated temporary Git repositories with realistic UltiMaker tag histories (`v17.0.0-4`, `v16.3.0-1`, `v605.0.1-dev`, `v3466.0.1`, `v2026.05.13-dev`, `v12.3390.1-dev`, and untagged repositories) and verifies version formats, repository routing, `*-merge-*` glob compatibility, and `dpkg --compare-versions` monotonicity.
