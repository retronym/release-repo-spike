# Spike: releasing JVM libraries from a separate release repository

## Problem

In the usual setup a library repository holds its own publishing credentials (a Central Portal token and a PGP key) as repository secrets, and a tag push runs a workflow that builds, signs and uploads in one step. Anyone with write access can then reach those secrets: a workflow on any branch, or a tag pushed on any commit, runs with them. The release job also shares the Actions cache with ordinary CI, so a poisoned cache entry from a pull request build can end up in a release.

This spike tries the alternative: the source repository holds no publishing credential at all. A separate, public release repository holds the only release workflow and the signing key, in an environment that needs a human approval. It answers what that costs and where the gaps are.

## What was built

- [`retronym/release-spike-lib`](https://github.com/retronym/release-spike-lib): a toy sbt library cross-built for Scala 2.13 and 3, with CI on pull requests and `main`. A ruleset makes `main` change only through pull requests (no force-push, no deletion, no bypass actors); a tag ruleset stops `v*` tags from being moved or deleted once pushed. It has no secrets.
- [`retronym/release-repo-spike`](https://github.com/retronym/release-repo-spike) (this repository, public): [`release.yml`](.github/workflows/release.yml), dispatched with a repository and a tag, in three jobs:
  - **Verify** reads the GitHub API only; it runs no project code and gets no secret. It requires the repository to be listed in [`config/repos.json`](config/repos.json), the tag to be annotated, its commit to be on the default branch and to be the merge commit of a pull request approved by a maintainer other than its author (on the final head commit, before the merge), the default branch to still require pull requests, and the configured CI workflow to have succeeded on push for that exact commit. It passes the commit SHA on; nothing later uses the tag.
  - **Stage** checks out the source at that SHA and builds the *release candidate*: it runs the build command from `config/repos.json` (`+publish` into a local Maven layout directory), and stages the unsigned files as the workflow artifact `candidate`. It has `permissions: {}` and no secrets. Project code controls this job's summary and outputs, so nothing downstream reads them.
  - **Inspect** runs no project code. It downloads the candidate, drops build-tool checksums, checks every path against the configured group and version, computes the SHA-256 manifest and shows it in its summary. Its manifest digest is what the approver sees and what Promote is held to.
  - **Promote** runs only after a required reviewer approves the deployment to the `release` environment (the *promotion gate*). It checks out only this repository's scripts and downloads the staged candidate. It reruns Inspect's checks and requires the same manifest digest. Then it signs with gpg, adds `.md5`/`.sha1`, and zips a Central Portal *deployment bundle*. It attests build provenance for the jars and POMs and uploads the bundle as a workflow artifact. Uploading to Central is a dry run: the job stops after building the bundle.
  - All jobs: `cache-mode: none`, actions pinned by commit SHA, top-level `permissions: {}` with per-job grants, `persist-credentials: false`.
- [`poll.yml`](.github/workflows/poll.yml): an optional scheduled job that dispatches `release.yml` for each new `vX.Y.Z` tag in the configured repositories. The source repository needs no credential for this repository; the release repository pulls.
- [`configure-github.sh`](scripts/configure-github.sh): the release repository's settings as a script, so they can be reviewed and reapplied.

The signing key is a throwaway ed25519 test key generated for the spike, stored only as the `release` environment secret `PGP_SECRET_KEY`.

## What enforces each check

The [README](README.md#threats-and-mitigations) has the threat model: each threat, its mitigation, and whether a GitHub setting, the platform or workflow code enforces it.

## Result

Release `v0.2.0` of the toy library went through end to end ([run](https://github.com/retronym/release-repo-spike/actions/runs/50702350417)): Verify passed, Stage produced 8 files for the two Scala versions, a human approved the `release` deployment, and Promote signed them and built a 40-file Central Portal bundle. Signatures, checksums and the provenance attestation verify locally. Release `v0.3.0` repeated this with the Inspect job in place ([run](https://github.com/retronym/release-repo-spike/actions/runs/50725838888)): Inspect and Promote computed the same manifest digest, and the bundle again verified locally.

## Negative tests

Transcript and run links: [TRANSCRIPT.md](TRANSCRIPT.md).

| Attempt | Result | What stopped it |
|---|---|---|
| Annotated tag on a branch that was never merged | Rejected at Verify: compare status `diverged` | Verify (ancestry check) |
| Lightweight tag on a merged commit | Rejected at Verify: lightweight tag | Verify (tag object type) |
| Tag on the merge commit of a PR merged without review | Rejected at Verify: no approval | Verify (reviews API); the source ruleset allowed the merge because it requires 0 approvals |
| Tag on an approved PR's merge commit whose CI failed on push | Rejected at Verify: `ci.yml` concluded `failure` | Verify (CI workflow run for the SHA); the source ruleset does not require status checks, so the merge itself was allowed |
| `release.yml` edited on a branch and dispatched from it | Verify and Stage ran; Promote refused: `Branch "stage-promote-terms" is not allowed to deploy to release due to environment protection rules` | Setting: environment deployment branch policy (`main` only) |
| Cache restore inside a release job (setup-sbt's own `actions/cache` step) | `cache read denied: token has no readable scopes` | GitHub: `cache-mode: none` |
| Dispatcher approving their own release | `current_user_can_approve: false` | Setting: `prevent_self_review` on the environment |
| Workflow in the source repository reading `secrets.PGP_SECRET_KEY` | Empty | Platform: secrets are per repository |
| Same, in a job using an environment also named `release` | Empty | Platform: environments are per repository |
| Source `GITHUB_TOKEN` dispatching `release.yml` | HTTP 403 | Platform: the token is scoped to its own repository |
| Source `GITHUB_TOKEN` listing the release environment's secrets, or creating a branch in the release repository | 404 / 403 | Same |
| Source workflow calling `release.yml` as a reusable workflow with `secrets: inherit` | Refused at parse time: not `workflow_call` | Platform; and had it been reusable, it would run with the caller's secrets and environments, not this repository's |

One gap found while testing: GitHub accepts an approving review on an already merged pull request. Verify now requires the approval to predate the merge.

## Cross-builds and sbt plugins

A single `sbt +publish` covers cross Scala versions in one Stage job. Builds that need several runners (Scala.js and Native toolchains, several JDKs, OS-specific artifacts) would need a matrix of Stage jobs, each uploading an artifact and its manifest, merged and checked in Promote; that is mechanical.

`sbt-ci-release` (and `sbt-sonatype`/`sbt-pgp`'s `publishSigned`) sign and upload inside the same sbt process that loaded the project's build, which is the step this design takes apart. Under this design the project keeps its build metadata (POM settings, `sbt-dynver` if it likes) and the release repository runs plain `+publish` to a local directory; signing and upload move to Promote. Two details:

- `sbt-dynver` derives the version from git tags, but Stage checks out a SHA with depth 1, so the tag is absent. Either fetch the tag and check that dynver's version equals the tag's, or (as here) set `ThisBuild / version` from the verified tag.
- sbt 1.11+ has built-in Central Portal support (`localStaging`, `sonaUpload`, `sonaRelease`). Promote could use it to upload the bundle, but that means running sbt beside the secret; a small `curl` against the Portal publisher API keeps Promote free of any build tool.

## Provenance

`actions/attest-build-provenance` records the workflow that produced the artifacts: its subject is the jar or POM digest, its signer is `retronym/release-repo-spike/.github/workflows/release.yml@refs/heads/main`, and its source repository and digest are the release repository and its `main` commit, not the library and its tagged commit. The library's commit appears nowhere except as a dispatch input. `gh attestation verify --repo retronym/release-spike-lib` finds nothing (HTTP 404); consumers must name the release repository. Adding the source repository and SHA to a custom predicate (`actions/attest`) would make the link explicit; Sigstore-based verification in the Maven ecosystem is not common yet, so the attestation is mostly for later audits.

## What the approver sees

The run page shows a "Review deployments" prompt for `release` once Verify, Stage and Inspect finish. Before approving, the approver can read:

- Verify's summary: each check passed, the PR and its approver, the CI run, a compare link from the previous release tag and the build-affecting files changed since then (`*.sbt`, `project/`, `.github/`).
- Inspect's summary: the SHA-256 of every file to be signed, and the manifest digest Promote will require.

Stage's summary is also on the page, but project code wrote it and it can say anything; the first version of this spike showed the hashes there. Inspect now computes them in a job that runs no project code.

What they cannot see is whether the build produced what the source says. Malicious build code (from a reviewed-but-subverted PR, or a compromised dependency or plugin) cannot read the key, but it can tamper with this one release's artifacts. Two cheap mitigations: read the build-file diff since the last release (the summary lists it), and compare the hashes against an independent rebuild. sbt produces reproducible jars by default, so a second Stage job on a separate runner, compared in Inspect, or a maintainer's local build, should match byte for byte; a mismatch is a reason not to approve. A second build of `v0.2.0` ([run 50724003993](https://github.com/retronym/release-repo-spike/actions/runs/50724003993), a fresh runner a day later) produced all 8 jars and POMs byte-identical to the released ones, so the check looks practical for sbt projects. Wiring it into Inspect as a required comparison was not done.

The approval UI also has a near-miss: on a PR opened by a bot, GitHub asks a maintainer to "approve" running its CI workflows. That approval is not a PR review, and during the spike it was mistaken for one. Verify reads the reviews API, so it caught the difference.

## Cost for about 12 repositories

Actions minutes on public repositories are free, and the release repository is public, so the running cost is nil. A release adds one Stage job (about the length of the project's packaging) and three short jobs. The real cost is maintenance:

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

## Prior art

No published setup was found that matches this one exactly: a public release repository releasing many JVM libraries, with API-based admission checks. The pieces all have precedents.

- **Kubernetes image promoter** ([promo-tools](https://sigs.k8s.io/promo-tools/docs/promotion-pull-requests.md), [KEP-1734](https://www.kubernetes.dev/resources/keps/1734/)). Images are built into staging registries and promoted to production by a reviewed PR to a manifest in a separate repository (`kubernetes/k8s.io`). The promoter copies them, signs them and produces SLSA provenance ([2026 rewrite](https://kubernetes.io/blog/2026/03/17/image-promoter-rewrite)). It is the closest analogue: promotion is a reviewed change in a repository the source projects cannot write to.
- **Apache Trusted Releases** ([ATR](https://tooling.apache.org/trusted-releases.html), [trusted publishing](https://releases.apache.org/docs/trusted-publishing)). A foundation-run platform where release candidates are staged (including uploads from GitHub Actions), voted on and promoted. Automated signing requires reproducible builds, and they are rebuilt on trusted hardware rather than on GitHub Actions. That is the independent rebuild this spike leaves as an open question.
- **Jenkins JEP-229 and repository-permissions-updater** ([JEP-229](https://jenkins.io/jep/229), [docs](https://www.jenkins.io/doc/developer/publishing/releasing-cd/)). A central repository decides who may upload which plugin and writes per-plugin upload tokens into each plugin repository's secrets. Credentials still end up in the source repositories, but each token covers only that plugin's coordinates.
- **slsa-github-generator** ([design](https://security.googleblog.com/2022/04/improving-software-supply-chain.html), [GitHub on reusable workflows](https://github.blog/enterprise-software/devsecops/enhance-build-security-and-reach-slsa-level-3-with-github-artifact-attestations/)). It isolates the build from provenance signing in separate jobs on separate VMs and passes data through job outputs, the same split as Stage and Promote here.
- **Trusted publishing** on PyPI, npm and NuGet ([PyPI](https://docs.pypi.org/trusted-publishers/), [npm](https://docs.npmjs.com/trusted-publishers)). OIDC replaces stored tokens, and the recommended workflows separate the build job from the publish job. No authoritative source was found for an equivalent on Maven Central; current Central guides ([Eclipse CBI](https://eclipse.dev/cbi/best-practices/github-actions/central-portal/), [sbt](https://www.scala-sbt.org/2.x/docs/en/recipes/central.html)) still use a stored portal token and PGP key.
- **The same concern raised in single repositories**: a [kongctl proposal](https://github.com/Kong/kongctl/issues/2561) to move signing off the runner that ran build hooks, and [action-maven-publish](https://github.com/jskov/action-maven-publish)'s warning that any Maven plugin or dependency can read the GPG key.
- **GitHub's own roadmap** ([2026 Actions security roadmap](https://github.blog/news-insights/product-news/whats-coming-to-our-github-actions-2026-security-roadmap/), March 2026). It plans secrets bound to environments, branches and workflow paths, secrets delivered to trusted reusable workflows without callers passing them, ruleset policies on which events and actors may start workflows (e.g. `workflow_dispatch` for maintainers only), and secret management separated from write access. If these ship, much of this design could live in the source repository itself. A separate repository would still keep a different set of writers. Check the changelog for what has shipped before choosing.

## Open questions

- **Unverified toolchain download.** `sbt/setup-sbt` checks the sbt launcher's signature in monitor-only mode (`fail: false`). Under `permissions: {}` it also logs `Attestation disabled: no token available`. So the launcher Stage runs is effectively unverified. Pinning a launcher checksum in this repository, or a runner image with sbt preinstalled, would close that.

- **Central token scope.** Central has no trusted publishing, so a long-lived Portal token stays in the environment, and it can publish to every namespace its account owns. One account per organisation, used only here, limits the damage.
- **Admins of the release repository** can still change the environment's protections, rulesets and secrets. "Admin bypass off" stops admins skipping the approval, not reconfiguring it. Keeping that group small, and watching the audit log, is the control.
- **Stronger review and CI checks.** Verify trusts that the CI workflow at the tagged commit is the reviewed one, because it came in through a reviewed PR. It could also require a signed tag (`verification.verified`), or require that the reviewer did not push the last commit (the ruleset's `require_last_push_approval`).
- **Single maintainer.** With one account, nobody can approve their own PR or their own dispatch. This spike used a bot to open PRs (which needs the source repository's "Allow GitHub Actions to create and approve pull requests" setting, best left off in production), set both rulesets to 0 required approvals, and relied on `poll.yml` to dispatch so the same person could approve. A real team needs two people per release and at least one required approval in the rulesets.
- **Independent rebuild.** Is a second, isolated Stage job, whose hashes Inspect requires to match before the gate, worth its minutes? It would turn tampering from "noticed by a careful approver" into "stopped".
- **Real upload and a second promotion step.** The dry run stops before the Portal API. Uploading with `publishingType=USER_MANAGED` would add a second stage on Central's side. The deployment is validated (PENDING → VALIDATING → VALIDATED) but not published until a separate call publishes it, or drops it. That allows two-step promotion: promote to Central staging after the first approval, check the validated deployment, then publish after a second approval (a second job and environment). This needs testing against a real namespace.
