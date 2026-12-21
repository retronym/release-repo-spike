# Spike: releasing JVM libraries from a separate release repository

## Problem

In the usual setup a library repository holds its own publishing credentials (a Central Portal token and a PGP key) as repository secrets, and a tag push runs a workflow that builds, signs and uploads in one step. Anyone with write access can then reach those secrets: a workflow on any branch, or a tag pushed on any commit, runs with them. The release job also shares the Actions cache with ordinary CI, so a poisoned cache entry from a pull request build can end up in a release.

This spike tries the alternative: the source repository holds no publishing credential at all. A separate, public release repository holds the only release workflow and the signing key, in an environment that needs a human approval. It answers what that costs and where the gaps are.

## What was built

- [`retronym/release-spike-lib`](https://github.com/retronym/release-spike-lib): a toy sbt library cross-built for Scala 2.13 and 3, with CI on pull requests and `main`. A ruleset makes `main` change only through pull requests (no force-push, no deletion, no bypass actors); a tag ruleset stops `v*` tags from being moved or deleted once pushed. It has no secrets.
- [`retronym/release-repo-spike`](https://github.com/retronym/release-repo-spike) (this repository, public): [`release.yml`](.github/workflows/release.yml), dispatched with a repository and a tag, in three jobs:
  - **Verify** reads the GitHub API only; it runs no project code and gets no secret. It requires the repository to be listed in [`config/repos.json`](config/repos.json), the tag to be annotated, its commit to be on the default branch and to be the merge commit of a pull request approved by a maintainer other than its author (on the final head commit, before the merge), the default branch to still require pull requests, and the configured CI workflow to have succeeded on push for that exact commit. It passes the commit SHA on; nothing later uses the tag.
  - **Build** checks out the source at that SHA, runs the build command from `config/repos.json` (`+publish` into a local Maven layout directory), writes a SHA-256 manifest, shows it in the job summary and uploads the files as a workflow artifact. It has `permissions: {}` and no secrets.
  - **Publish** runs in the `release` environment. It checks out only this repository's scripts, downloads the artifact, checks the manifest digest against Build's output, every file against the manifest and every path against the configured group and version, then signs with gpg, adds `.md5`/`.sha1`, and zips a Central Portal bundle. It attests build provenance for the jars and POMs and uploads the bundle as a workflow artifact. Uploading to Central is a dry run: the job stops after building the bundle.
  - All jobs: `cache-mode: none`, actions pinned by commit SHA, top-level `permissions: {}` with per-job grants, `persist-credentials: false`.
- [`poll.yml`](.github/workflows/poll.yml): an optional scheduled job that dispatches `release.yml` for each new `vX.Y.Z` tag in the configured repositories. The source repository needs no credential for this repository; the release repository pulls.
- [`configure-github.sh`](scripts/configure-github.sh): the release repository's settings as a script, so they can be reviewed and reapplied.

The signing key is a throwaway ed25519 test key generated for the spike, stored only as the `release` environment secret `PGP_SECRET_KEY`.

## What enforces each check

| Check | Enforced by |
|---|---|
| Only the release repository's `main` workflow can use the key | Setting: environment `release` allows deployments from `main` only. Setting: ruleset on `main` (PRs only, no force-push, no bypass) |
| A human approves each publish | Setting: environment required reviewer, `prevent_self_review`, admin bypass off (public repository) |
| Source repository workflows cannot reach the key | Platform: secrets and environments are per repository; a `workflow_dispatch` or reusable-workflow call from another repository is refused (see negative tests) |
| Tag is annotated, on the default branch, from an approved, merged PR, with green CI | Workflow code: `scripts/verify.sh`, using the source repository's public API |
| Default branch requires PRs | Setting in the source repository, *checked* by Verify, which does not trust it alone |
| Release tags are not moved after the fact | Setting: tag ruleset in the source repository; also moot, since Verify pins the SHA |
| Build code cannot read the key | Workflow structure: Build and Publish are separate jobs on separate runners; Build gets no secret and no token permissions |
| No cache poisoning from CI | Separate repository (separate cache scope) plus `cache-mode: none` on every release job |
| Artifacts signed are those built | Workflow code: manifest digest passed as a job output, re-checked in Publish |
| Only expected coordinates are signed | Workflow code: path and file-name checks against the configured group and the tag's version |

## Result

Release `v0.2.0` of the toy library went through end to end ([run](https://github.com/retronym/release-repo-spike/actions/runs/50702350417)): Verify passed, Build produced 8 files for the two Scala versions, a human approved the `release` deployment, and Publish signed them and built a 40-file Central Portal bundle. Signatures, checksums and the provenance attestation verify locally.

## Negative tests

Transcript and run links: [TRANSCRIPT.md](TRANSCRIPT.md).

| Attempt | Result | What stopped it |
|---|---|---|
| Annotated tag on a branch that was never merged | Rejected at Verify: compare status `diverged` | Verify (ancestry check) |
| Lightweight tag on a merged commit | Rejected at Verify: lightweight tag | Verify (tag object type) |
| Tag on the merge commit of a PR merged without review | Rejected at Verify: no approval | Verify (reviews API); the source ruleset allowed the merge because it requires 0 approvals |
| Tag on an approved PR's merge commit whose CI failed on push | Rejected at Verify: `ci.yml` concluded `failure` | Verify (CI workflow run for the SHA); the source ruleset does not require status checks, so the merge itself was allowed |
| Dispatcher approving their own release | `current_user_can_approve: false` | Setting: `prevent_self_review` on the environment |
| Workflow in the source repository reading `secrets.PGP_SECRET_KEY` | Empty | Platform: secrets are per repository |
| Same, in a job using an environment also named `release` | Empty | Platform: environments are per repository |
| Source `GITHUB_TOKEN` dispatching `release.yml` | HTTP 403 | Platform: the token is scoped to its own repository |
| Source `GITHUB_TOKEN` listing the release environment's secrets, or creating a branch in the release repository | 404 / 403 | Same |
| Source workflow calling `release.yml` as a reusable workflow with `secrets: inherit` | Refused at parse time: not `workflow_call` | Platform; and had it been reusable, it would run with the caller's secrets and environments, not this repository's |

One gap found while testing: GitHub accepts an approving review on an already merged pull request. Verify now requires the approval to predate the merge.

## Cross-builds and sbt plugins

A single `sbt +publish` covers cross Scala versions in one Build job. Builds that need several runners (Scala.js and Native toolchains, several JDKs, OS-specific artifacts) would need a matrix of Build jobs, each uploading an artifact and its manifest, merged and checked in Publish; that is mechanical.

`sbt-ci-release` (and `sbt-sonatype`/`sbt-pgp`'s `publishSigned`) sign and upload inside the same sbt process that loaded the project's build, which is the step this design takes apart. Under this design the project keeps its build metadata (POM settings, `sbt-dynver` if it likes) and the release repository runs plain `+publish` to a local directory; signing and upload move to Publish. Two details:

- `sbt-dynver` derives the version from git tags, but Build checks out a SHA with depth 1, so the tag is absent. Either fetch the tag and check that dynver's version equals the tag's, or (as here) set `ThisBuild / version` from the verified tag.
- sbt 1.11+ has built-in Central Portal support (`localStaging`, `sonaUpload`, `sonaRelease`). Publish could use it to upload the bundle, but that means running sbt beside the secret; a small `curl` against the Portal publisher API keeps Publish free of any build tool.

## Provenance

`actions/attest-build-provenance` records the workflow that produced the artifacts: its subject is the jar or POM digest, its signer is `retronym/release-repo-spike/.github/workflows/release.yml@refs/heads/main`, and its source repository and digest are the release repository and its `main` commit, not the library and its tagged commit. The library's commit appears nowhere except as a dispatch input. `gh attestation verify --repo retronym/release-spike-lib` finds nothing (HTTP 404); consumers must name the release repository. Adding the source repository and SHA to a custom predicate (`actions/attest`) would make the link explicit; Sigstore-based verification in the Maven ecosystem is not common yet, so the attestation is mostly for later audits.

## What the approver sees

The run page shows a "Review deployments" prompt for `release` once Verify and Build finish. Before approving, the approver can read:

- Verify's summary: each check passed, the PR and its approver, the CI run, a compare link from the previous release tag and the build-affecting files changed since then (`*.sbt`, `project/`, `.github/`).
- Build's summary: the SHA-256 of every file to be signed, and the manifest digest Publish will hold Build to.

What they cannot see is whether the build produced what the source says. Malicious build code (from a reviewed-but-subverted PR, or a compromised dependency or plugin) cannot read the key, but it can tamper with this one release's artifacts. Two cheap mitigations: read the build-file diff since the last release (the summary lists it), and compare the hashes against an independent rebuild. sbt produces reproducible jars by default, so a second Build job on a separate runner, or a maintainer's local build, should match byte for byte; a mismatch is a reason not to approve. That second build was not tried here.

The approval UI also has a near-miss: on a PR opened by a bot, GitHub asks a maintainer to "approve" running its CI workflows. That approval is not a PR review, and during the spike it was mistaken for one. Verify reads the reviews API, so it caught the difference.

## Cost for about 12 repositories

Actions minutes on public repositories are free, and the release repository is public, so the running cost is nil. A release adds one Build (about the length of the project's packaging) and two short jobs. The real cost is maintenance:

- one entry per library in `config/repos.json` (group, CI workflow, build command), changed through a PR to the release repository;
- keeping pinned action SHAs current (Dependabot works on the release repository);
- a person to approve each release, who is not the dispatcher (`prevent_self_review`), and who should read the summaries rather than click through;
- per-library migration: remove release workflows and secrets from the source repositories, add the rulesets, and agree a tagging convention (annotated `vX.Y.Z` on a merge commit).

A private release repository would need GitHub Enterprise for required reviewers and blocking admin bypass. Nothing in it needs to be secret except the environment secrets, which stay secret in a public repository.

## Moving from `sbt-ci-release`

For an organisation using `sbt-ci-release` today:

1. Leave the plugin's settings in each build (POM metadata, dynver) but stop running `ci-release` in the source repository: delete the tag-triggered workflow and the `PGP_SECRET`, `PGP_PASSPHRASE`, `SONATYPE_*` secrets there.
2. Add the repository to `config/repos.json` with a build command that runs `+publish` (or a `publishLocal`-style task) to the staging directory with the tag's version.
3. Add the source rulesets: `main` through PRs with at least one approval and required CI, and the release tag ruleset.
4. Release by pushing an annotated tag on the merge commit and dispatching (or letting `poll.yml` dispatch), then approving.
5. Snapshots: `ci-release` also publishes snapshots on `main`. Either drop them or publish them from the release repository on a schedule without the approval gate. That needs a separate environment and a token that can publish only snapshots, which Central does not offer, so dropping them is simpler.

## Open questions

- **Central token scope.** Central has no trusted publishing, so a long-lived Portal token stays in the environment, and it can publish to every namespace its account owns. One account per organisation, used only here, limits the damage.
- **Admins of the release repository** can still change the environment's protections, rulesets and secrets. "Admin bypass off" stops admins skipping the approval, not reconfiguring it. Keeping that group small, and watching the audit log, is the control.
- **Stronger review and CI checks.** Verify trusts that the CI workflow at the tagged commit is the reviewed one, because it came in through a reviewed PR. It could also require a signed tag (`verification.verified`), or require that the reviewer did not push the last commit (the ruleset's `require_last_push_approval`).
- **Single maintainer.** With one account, nobody can approve their own PR or their own dispatch. This spike used a bot to open PRs (which needs the source repository's "Allow GitHub Actions to create and approve pull requests" setting, best left off in production), set both rulesets to 0 required approvals, and relied on `poll.yml` to dispatch so the same person could approve. A real team needs two people per release and at least one required approval in the rulesets.
- **Independent rebuild.** Is a second, isolated Build job, required to match hashes before Publish, worth its minutes? It would turn tampering from "noticed by a careful approver" into "stopped".
- **Real upload.** The dry run stops before the Portal API. The upload step, and the wait for validation, need testing against a staging namespace.
