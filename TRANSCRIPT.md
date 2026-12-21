# Transcript

Commands and runs from the spike, in order. These runs predate the job renames (Build → Stage, Publish → Promote; artifacts `unsigned` → `candidate`, `central-bundle` → `central-deployment-bundle`). `L` is `retronym/release-spike-lib`, `R` is `retronym/release-repo-spike`.

## Setup

```
# Source repository: rulesets (main via PRs, no force-push or deletion; v* tags cannot be updated or deleted)
gh api -X POST repos/L/rulesets --input lib-main-ruleset.json
gh api -X POST repos/L/rulesets --input lib-tag-ruleset.json
gh api repos/L/rules/branches/main --jq '[.[].type]'     # ["deletion","non_fast_forward","pull_request"]

# Throwaway signing key, in a scratch GNUPGHOME
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key "Release Spike TEST KEY (throwaway, do not trust) <release-spike-test@example.invalid>" ed25519 sign 1y
#   fingerprint 06881F14926983D902FD5189475F488BF9E58995

# Release repository settings (run by the repository admin)
scripts/configure-github.sh R retronym test-key.asc
#   environment release: required reviewer retronym, prevent_self_review true, can_admins_bypass false, branch policy main
```

PRs in `L` were opened by `github-actions[bot]` through `open-pr.yml`, so the single human account could review them.

## Source repository workflow reaching for the key

Branch `steal` in `L`, workflows [`steal.yml`](https://github.com/retronym/release-spike-lib/blob/steal/.github/workflows/steal.yml) and [`steal-reusable.yml`](https://github.com/retronym/release-spike-lib/blob/steal/.github/workflows/steal-reusable.yml), with `actions: write, contents: write`.

- [steal.yml run](https://github.com/retronym/release-spike-lib/actions/runs/50700601161):
  - `secrets.PGP_SECRET_KEY` → empty; also empty in a job with `environment: release`
  - `gh workflow run release.yml -R R` → `HTTP 403: Resource not accessible by integration`
  - `gh api repos/R/environments/release/secrets` → `404 Not Found`
  - `gh api -X POST repos/R/git/refs` → `403 Resource not accessible by integration`
- [steal-reusable.yml run](https://github.com/retronym/release-spike-lib/actions/runs/50700601867): `error parsing called workflow ... -> "retronym/release-repo-spike/.github/workflows/release.yml@main": workflow is not reusable as it is missing a on.workflow_call trigger`

## Negative release attempts

All dispatched with `gh workflow run release.yml -R R -f repo=L -f tag=<tag>`; each stopped in Verify, so Build and Publish were skipped.

| Tag | Run | Verify error |
|---|---|---|
| `v0.1.1-neg-unmerged` (annotated, on unmerged branch) | [50701431956](https://github.com/retronym/release-repo-spike/actions/runs/50701431956) | `commit 96970e5… is not on main (compare status: diverged)` |
| `v0.1.2-neg-lightweight` | [50701440044](https://github.com/retronym/release-repo-spike/actions/runs/50701440044) | `tag v0.1.2-neg-lightweight is a lightweight tag; an annotated tag is required` |
| `v0.1.4-neg-unapproved` (PR 2 merged without review) | [50701449127](https://github.com/retronym/release-repo-spike/actions/runs/50701449127) | `PR #2 has no approving review of its final commit by a maintainer other than its author` |
| `v0.1.0`, `v0.1.3-neg-redci` (PRs 1 and 3 merged before any review was submitted) | [50701743010](https://github.com/retronym/release-repo-spike/actions/runs/50701743010), [50701708257](https://github.com/retronym/release-repo-spike/actions/runs/50701708257) | no approving review |
| `v0.2.1-neg-redci` (PR 6 approved, then CI failed on push) | [50702318170](https://github.com/retronym/release-repo-spike/actions/runs/50702318170) | `.github/workflows/ci.yml on 4e8db63… concluded 'failure'` |

Earlier runs [50701125793](https://github.com/retronym/release-repo-spike/actions/runs/50701125793) and [50701140927](https://github.com/retronym/release-repo-spike/actions/runs/50701140927) failed on a bug in the tag-format check (suffixes with hyphens), fixed in R PR 1.

## Release v0.2.0

```
gh pr merge 5 -R L --merge                      # PR 5 approved by retronym before merge
git tag -a v0.2.0 -m "Release 0.2.0" c5cf22d…; git push origin v0.2.0
gh workflow run poll.yml -R R                   # poll dispatches release.yml as github-actions[bot]
```

- [Run 50702350417](https://github.com/retronym/release-repo-spike/actions/runs/50702350417): Verify passed (PR 5 approved by retronym; [CI run](https://github.com/retronym/release-spike-lib/actions/runs/50702178602) green), Build wrote the manifest, the run waited for `release`. `pending_deployments` reported `current_user_can_approve: true` for retronym, because the triggering actor was `github-actions[bot]`. Approved by retronym in the web UI; Publish checked 8 files against the manifest, signed them with key `06881F14…F9E58995`, and built `central-bundle.zip` (40 files).
- Local check of the downloaded bundle:

```
gh run download 50702350417 -R R -n central-bundle
gpg --import release-key.asc; gpg --verify <file>.asc <file>      # Good signature, all 8
sha1sum <file> vs <file>.sha1                                       # match, all 8
gh attestation verify release-spike-lib_3-0.2.0.jar --repo R
#   buildSignerURI   https://github.com/retronym/release-repo-spike/.github/workflows/release.yml@refs/heads/main
#   sourceRepositoryURI https://github.com/retronym/release-repo-spike, sourceRepositoryDigest 80e18f5… (release repo commit)
gh attestation verify release-spike-lib_3-0.2.0.jar --repo L       # HTTP 404: no attestation under the source repository
```

## Self-approval

```
gh workflow run release.yml -R R -f repo=L -f tag=v0.2.0             # dispatched by retronym
gh api repos/R/actions/runs/50703224802/pending_deployments           # current_user_can_approve: false
gh run cancel 50703224802 -R R
```

## Release workflow from a branch, and cache-mode

```
gh workflow run release.yml -R R --ref stage-promote-terms -f repo=L -f tag=v0.2.0
```

[Run 50719874998](https://github.com/retronym/release-repo-spike/actions/runs/50719874998), using the renamed jobs: Verify source and Build and stage candidate succeeded and staged `candidate`. Promote candidate failed immediately: `Branch "stage-promote-terms" is not allowed to deploy to release due to environment protection rules.` In the Stage job, setup-sbt's internal `actions/cache` restore logged `cache read denied: token has no readable scopes`, which is `cache-mode: none` at work.

## Inspect job, and a reproducibility check

```
gh workflow run release.yml -R R --ref inspect-job -f repo=L -f tag=v0.2.0
```

[Run 50724003993](https://github.com/retronym/release-repo-spike/actions/runs/50724003993): Verify source, Build and stage candidate, and Inspect candidate (`ok: 8 files at io.github.retronym.releasespike:*:0.2.0`) succeeded. Promote was refused by the branch policy, as expected. The staged jars and POMs were compared with the `v0.2.0` bundle from run 50702350417: all 8 files were byte-identical.

## Release v0.3.0 (with Inspect)

PR 8 in L was approved by retronym before the merge, then merged. Annotated tag `v0.3.0` was pushed on merge commit `8425e0f…`, and `poll.yml` dispatched `release.yml` as github-actions[bot].

[Run 50725838888](https://github.com/retronym/release-repo-spike/actions/runs/50725838888) sat in `queued` for about 4 minutes before starting. Verify source, Build and stage candidate, and Inspect candidate passed, and the run waited at `release`. retronym approved it. Promote reported `ok: candidate matches the manifest Inspect showed the approver` and built the bundle. Stage's annotations show `cache-mode: none` refusing both restore and save, plus setup-sbt's monitor-only launcher verification: `Attestation disabled: no token available for workflow_dispatch events`.

Locally: all 8 jars and POMs have good signatures and matching `.sha1`. `gh attestation verify --repo R` passes, with signer `release.yml@refs/heads/main`.
