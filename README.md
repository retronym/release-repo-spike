# release-repo-spike

A working demo of releasing JVM libraries from a **separate release repository**. The library repositories hold no publishing credential. This repository holds the only release workflow and the signing key, behind an environment that needs a human approval.

The design is for projects where many people have write access to the library repositories. In the usual setup, a tag-triggered workflow in the library repository builds, signs and uploads in one step with repository secrets. Then anyone who can push a branch or a tag can reach those secrets, and the release build shares its cache with pull-request CI. Here, write access to a library repository is not enough to sign a release.

SPIKE.md has the results, negative tests, costs and open questions: [SPIKE.md](SPIKE.md). The commands and run links are in [TRANSCRIPT.md](TRANSCRIPT.md). This README covers how the release path works and what it defends against.

Publishing is a **dry run**: Promote signs with a throwaway test key and builds a Central Portal bundle, but uploads nothing.

## Terms

The workflow uses standard release-engineering terms: verify the source, build and **stage** a release candidate once, then **promote** those exact bytes through a gate. The table maps each term to this repository, to the Central Portal, and to SLSA.

| Term | Here | Central Portal / SLSA |
|---|---|---|
| **Admission** (source verification) | The **Verify** job. It decides from the GitHub API alone whether a tag may be released, and resolves it to a commit SHA | SLSA Source track: reviewed, protected-branch source |
| **Release candidate** | The unsigned files built from the verified SHA for the tag's version | — |
| **Stage** | The **Stage** job builds the candidate and stages it, unsigned, as the workflow artifact `candidate` | Old OSSRH: a staging repository. Portal: an uploaded deployment that is not yet published |
| **Promotion gate** | The `release` environment: a required reviewer who is not the dispatcher, admin bypass off, `main` only | — |
| **Inspection** | The **Inspect** job runs no project code. It checks the candidate's coordinates and computes the SHA-256 manifest the approver reviews | Portal: validation of an uploaded deployment |
| **Promote** | The **Promote** job, after approval. It recomputes the manifest and requires Inspect's digest, signs it and assembles the deployment bundle. Upload is a dry run here | Portal: upload the bundle as a *deployment*, then *publish* it (or *drop* it) |
| **Build once, promote** | The bytes promoted are the bytes staged. Promote never rebuilds; the manifest digest from Inspect ties the approved bytes to the signed bytes | Same principle as promoting a binary between repositories |
| **Deployment bundle** | `central-deployment-bundle.zip`: Maven repository layout with `.asc`, `.md5`, `.sha1` | Portal upload format |
| **Provenance / attestation** | `attest-build-provenance` over the promoted jars and POMs, signed as this repository's `release.yml` | SLSA Build provenance |

GitHub's word "deployment" means the environment approval (the promotion gate). Central's "deployment" means an uploaded bundle. The docs say which they mean.

## Overview

```mermaid
flowchart TB
  subgraph SRC["Library repository (e.g. release-spike-lib)"]
    direction TB
    PR["Reviewed pull request"] --> MAIN["main<br/>(ruleset: PRs only)"]
    MAIN --> CI["CI on PR and push<br/>compile + test<br/>(library repo runners)"]
    MAIN --> TAG["Annotated tag vX.Y.Z<br/>(tag ruleset: no move/delete)"]
  end

  subgraph REL["Release repository (this one, public)"]
    direction TB
    DISPATCH["workflow_dispatch<br/>repo + tag"] --> V["Verify<br/>API only, no code, no secrets"]
    V -- "commit SHA" --> B["Stage<br/>rebuild from source: compile + package<br/>(no tests) on release repo runner<br/>no secrets, no token permissions"]
    B -- "staged candidate:<br/>unsigned files" --> I["Inspect<br/>no project code:<br/>coordinates + SHA-256 manifest"]
    I -- "manifest digest" --> GATE{{"Promotion gate<br/>environment release:<br/>required reviewer"}}
    GATE --> P["Promote<br/>check, sign, bundle<br/>signing key, no project code"]
    POLL["poll.yml (optional)<br/>scheduled"] -.-> DISPATCH
  end

  MAINT(["Maintainer"]) --> DISPATCH
  APPROVER(["Approver<br/>(not the dispatcher)"]) --> GATE
  TAG -. "read via public API" .-> V
  SRC -. "checkout at SHA" .-> B
  P --> OUT["Signed Central bundle<br/>+ provenance attestation<br/>(upload: dry run)"]
```

The library repository is only ever *read*: through the public API in Verify and by a checkout at a fixed SHA in Stage. Nothing in it can write to this repository or start a run here.

## Where the build and tests run

| Step | Repository and runner | Runs project code? | What it does | Secrets / cache |
|---|---|---|---|---|
| CI | Library repo, its own runners, on every PR and push to `main` | Yes | Compiles and **tests** (`sbt +test`). Its outputs are thrown away | Library repo's own; cache allowed |
| Verify | Release repo | No | Reads the API to check that CI **succeeded on push for this exact SHA** | None |
| Stage | Release repo, fresh runner | Yes | **Rebuilds from source** at the verified SHA: compiles and packages (`+publish` to a local directory). **Does not run tests.** Its output is the candidate that gets signed | None; `permissions: {}`, `cache-mode: none` |
| Inspect | Release repo, fresh runner | No | Checks the candidate's coordinates and computes the manifest the approver sees. Stage's own summary and outputs are ignored, because project code wrote them | None |
| Promote | Release repo, fresh runner | No | Recomputes the manifest, requires Inspect's digest, then signs and bundles Stage's bytes. Only this repo's scripts and gpg run | `release` environment secrets |

So tests run once, in the library repository. The release repository relies on their result for the same commit rather than rerunning them, but it does not reuse CI's binaries: the released jars come from Stage's clean, cache-free rebuild. That keeps anything in the library repo's caches or runners out of the release, at the cost of one more compile.

Adding `+test` before `+publish` in a library's `build` command would rerun the tests in Stage. It costs minutes and mostly guards against tests that pass only with CI's cache or environment. Compile and package run in Stage and nowhere else in the release repo; Promote never rebuilds ("build once, promote").

## A release, step by step

```mermaid
sequenceDiagram
  actor Dev as Maintainer
  actor Rev as Approver
  participant Lib as Library repo
  participant V as Verify job
  participant B as Stage job
  participant I as Inspect job
  participant Env as Environment "release"
  participant P as Promote job

  Dev->>Lib: merge reviewed PR into main
  Lib->>Lib: CI runs on push to main
  Dev->>Lib: push annotated tag vX.Y.Z on the merge commit
  Dev->>V: dispatch release.yml (repo, tag)<br/>or poll.yml dispatches it
  V->>Lib: API: tag object, ancestry, PR, reviews, CI run, rulesets
  V-->>V: summary: checks, PR, approver, build files changed since last release
  V->>B: commit SHA, version
  B->>Lib: checkout at SHA (no credentials persisted)
  B-->>B: build release candidate (sbt +publish to a local directory)<br/>stage it unsigned as artifact "candidate"
  B->>I: candidate (Stage's summary and outputs are not used)
  I-->>I: no project code: check coordinates, SHA-256 manifest
  I-->>I: summary: every file hash, manifest digest
  I->>Env: request promotion (deployment to "release")
  Env->>Rev: Review deployments
  Rev->>Env: approve (after reading both summaries)
  Env->>P: release secrets
  P-->>P: recompute manifest, = Inspect's digest?<br/>paths = group/version?
  P-->>P: gpg sign, md5/sha1, zip bundle
  P-->>P: attest build provenance
  P-->>Dev: central-deployment-bundle.zip (dry run: no upload)
```

## Verify: what must hold before anything runs

Verify uses only the GitHub API and this repository's [`config/repos.json`](config/repos.json). Any failure stops the run before project code is checked out.

```mermaid
flowchart TD
  A["repo in config/repos.json?"] -->|no| X["reject"]
  A -->|yes| B["tag matches vX.Y.Z[-suffix]?"]
  B -->|no| X
  B -->|yes| C["default branch has an active<br/>pull_request rule?"]
  C -->|no| X
  C -->|yes| D["tag is annotated<br/>(tag object, not a commit)?"]
  D -->|no| X
  D -->|yes| E["commit is an ancestor of<br/>the default branch?"]
  E -->|no| X
  E -->|yes| F["commit is the merge commit<br/>of a PR into the default branch?"]
  F -->|no| X
  F -->|yes| G["approved by OWNER/MEMBER/COLLABORATOR,<br/>not the PR author, on the final head commit,<br/>before the merge?"]
  G -->|no| X
  G -->|yes| H["configured CI workflow succeeded<br/>on push for this SHA?"]
  H -->|no| X
  H -->|yes| OK["pass SHA + version to Stage"]
```

From here on, nothing uses the tag name. Every later step uses the commit SHA that Verify resolved, so moving the tag mid-run changes nothing.

## Threat model

**Assets.** The signing key (and, for a real upload, the Central Portal token); the integrity of published artifacts; the release workflow definition itself.

**Trusted.** GitHub's enforcement of environments, rulesets, token scopes and secret isolation; the human approver; the release repository's `main`, which changes only through pull requests.

**Not trusted.** Anyone with write access to a library repository; pull requests from forks; the library's build code and its dependencies and plugins; the library repository's settings, which Verify checks rather than assumes.

### Trust boundaries

```mermaid
flowchart TB
  subgraph U["Untrusted: library repository"]
    W["Writers, branches, tags,<br/>workflows, settings"]
    CODE["Build definition,<br/>plugins, dependencies"]
  end
  subgraph S["Semi-trusted: Stage job"]
    BJ["Runs CODE at a verified SHA<br/>no secrets · permissions: {} · cache-mode: none"]
  end
  subgraph T["Trusted: release repository main + environment"]
    VJ["Verify: API reads only"]
    IJ["Inspect: no project code<br/>manifest shown to approver"]
    PJ["Promote: signing key<br/>runs only release-repo scripts"]
  end
  W -- "public API reads" --> VJ
  CODE --> BJ
  BJ -- "candidate files only<br/>(summary and outputs ignored)" --> IJ
  IJ -- "manifest digest<br/>(re-checked in Promote)" --> PJ
  H(["Human approval"]) --> PJ
```

The Stage → Inspect edge is where the design still needs trust. Build code running in Stage cannot reach the key, but it decides what bytes get signed. It also controls everything else Stage writes: the job summary, job outputs and `$GITHUB_ENV`. So nothing downstream reads them, and the approver should trust only the Verify and Inspect summaries.

### Threats and mitigations

| # | Threat | Mitigation | Enforced by | Residual risk |
|---|---|---|---|---|
| 1 | A library-repo writer runs a workflow on any branch to read the signing key | The library repository has no publishing secrets. Environments and secrets are per repository | GitHub (tested: empty secret, 403/404 on the release repo) | None found |
| 2 | A library-repo workflow uses its `GITHUB_TOKEN` to dispatch the release, push to this repo, or call `release.yml` as a reusable workflow | Tokens are scoped to their own repository. `release.yml` has no `workflow_call` trigger. Polling runs *from* this repo | GitHub (tested: 403, parse-time refusal) | A personal access token with write to this repo, held by a library maintainer, breaks this; keep the release repo's writer list short |
| 3 | A tag on unreviewed, unmerged or red-CI code is released | Verify checks annotated tag, ancestry, PR merge commit, pre-merge approval by a maintainer other than the author, CI on push | Workflow code (`verify.sh`) | Verify trusts that the reviewed `ci.yml` is meaningful; a reviewed but weakened CI passes |
| 4 | Mirrored tags trigger a workflow file supplied by the attacker | Tags are never mirrored here. `release.yml` triggers only on `workflow_dispatch` and always runs from this repo's `main` | Design and environment branch policy (`main` only) | None if the rule holds; adding any `push: tags` trigger would undo it |
| 5 | Cache poisoned by pull-request CI is restored in a release | Separate repository (separate cache scope) and `cache-mode: none` on every job. No `cache:` on setup-java; `disk-cache: false` on setup-sbt | GitHub (`cache-mode`) | None found |
| 6 | Malicious build code reads the key | Stage and Promote are separate jobs on separate runners. Stage gets no secret and `permissions: {}` | Workflow structure | None found |
| 7 | Malicious build code tampers with this release's artifacts | Hashes, computed by Inspect, are shown to the approver. Build-definition files changed since the last release are listed. sbt jars are reproducible, so a rebuild can be compared | Human review | **Real.** Noticing it relies on a careful approver; an independent rebuild, compared in Inspect, would stop it (not built) |
| 7a | Malicious build code writes a misleading job summary (fake checks, fake hashes) or forges Stage's job outputs | Nothing downstream reads Stage's summary or outputs. Inspect recomputes the manifest from the files; Promote recomputes it again and requires Inspect's digest | Workflow structure | The approver must know to ignore Stage's summary; it still appears on the run page |
| 8 | Build code emits extra artifacts, or artifacts for other coordinates or versions | Promote checks every path against the configured group, the tag's version and an allowed file-name pattern | Workflow code (`candidate.sh`, in Inspect and Promote) | Artifact IDs within the group are not pinned |
| 9 | The candidate changes between approval and signing | Promote recomputes the manifest from the files it downloaded and requires the digest Inspect showed the approver; extra or altered files change the digest | Workflow code | None found |
| 10 | A compromised third-party action | Every action is pinned by commit SHA. Promote uses only checkout, download-artifact, attest-build-provenance and upload-artifact | Workflow code | Code at a pinned SHA is trusted as-is; composite actions may pull further dependencies (setup-sbt fetches a verification policy) |
| 11 | A release-repo writer edits `release.yml` to dump the key | `main` changes only through PRs (ruleset, no bypass actors). The environment accepts deployments from `main` only | GitHub settings | The spike's ruleset requires 0 approvals (single account). Production needs ≥1 approval and CODEOWNERS on `.github/` and `scripts/` |
| 12 | A release-repo writer dispatches a release of an arbitrary commit | The commit must pass Verify, and Promote needs an approver who is not the dispatcher | Workflow code and `prevent_self_review` | Two colluding maintainers |
| 13 | An approver rubber-stamps | Summaries show the PR, approver, CI run, build-file diff and hashes | Human | Real; process, not tooling |
| 14 | A repository admin turns off the protections | `can_admins_bypass: false` stops skipping the gate, but not reconfiguring it. Settings are scripted in `configure-github.sh` for review | GitHub audit log | Real; keep admins few and watch the audit log |
| 15 | Script injection through the `repo`/`tag` inputs | Inputs reach scripts only as environment variables. The repo must be on the allowlist; the tag must match a strict pattern. The build command comes from `repos.json`, not from the inputs | Workflow code | `run-name` interpolates the inputs, for display only |
| 16 | A fork pull request against this repository | `release.yml` has no PR trigger. Fork PRs get no secrets, and the environment admits only `main` | GitHub | None found |
| 17 | An approval minted by a bot ("Allow GitHub Actions to create and approve pull requests") | Verify counts only reviews whose author association is OWNER, MEMBER or COLLABORATOR and who did not open the PR | Workflow code | Leave that setting off in library repos (the spike turns it on to open PRs as a bot) |
| 18 | Theft of the Central Portal token (real upload) | Lives only in the `release` environment; used only by Promote | GitHub | Central has no trusted publishing, so the token is long-lived and covers every namespace of its account. Use a dedicated account |

### Why the release repository is public

On GitHub's Free and Team plans, environment required reviewers and blocking admin bypass apply only to public repositories; private repositories need Enterprise. Nothing here needs to be private: environment secrets stay secret in a public repository, and anyone can audit the workflow and the run summaries.

## Running a release

1. Merge the change to the library's `main` through a reviewed pull request and wait for CI on push.
2. Push an annotated tag on the merge commit: `git tag -a v1.2.3 -m "Release 1.2.3" <merge-sha> && git push origin v1.2.3`.
3. Dispatch, or let `poll.yml` pick the tag up:

   ```
   gh workflow run release.yml -R retronym/release-repo-spike -f repo=retronym/release-spike-lib -f tag=v1.2.3
   ```

4. A second maintainer opens the run and reads the Verify and Inspect summaries (not Stage's, which project code wrote), then approves the `release` deployment. GitHub does not let the dispatcher approve.
5. Download `central-deployment-bundle` from the run. In a real setup, Promote would upload it to the Central Portal.

## Adding a library

Add an entry to [`config/repos.json`](config/repos.json) through a pull request:

```json
"owner/name": {
  "group": "org.example",
  "ci_workflow": ".github/workflows/ci.yml",
  "build": "sbt -batch \"set ThisBuild / version := \\\"$VERSION\\\"\" \"set ThisBuild / publishTo := Some(MavenCache(\\\"staging\\\", file(\\\"$STAGING\\\")))\" +publish"
}
```

`build` runs in the library checkout with `VERSION` (from the tag) and `STAGING` (output directory) set. It must write a Maven repository layout and must not sign. In the library repository: remove any release workflow and publishing secrets, add a `main` ruleset (PRs, ≥1 approval, required CI) and a tag ruleset blocking update and deletion of `v*`.

## Repository settings

[`scripts/configure-github.sh`](scripts/configure-github.sh) applies them:

| Setting | Value |
|---|---|
| Environment `release` | required reviewer(s), `prevent_self_review: true`, `can_admins_bypass: false`, deployment branches: `main` only |
| Environment secret | `PGP_SECRET_KEY` (ASCII-armoured; the spike uses a throwaway key) |
| Ruleset on `main` | pull request required, no force-push, no deletion, no bypass actors |
| Workflow permissions | default read-only; Actions may not approve PRs |
| Repository secrets | none |

## Files

| Path | Purpose |
|---|---|
| [`.github/workflows/release.yml`](.github/workflows/release.yml) | Verify → Stage → Inspect → Promote |
| [`.github/workflows/poll.yml`](.github/workflows/poll.yml) | Scheduled dispatch for new `vX.Y.Z` tags |
| [`scripts/verify.sh`](scripts/verify.sh) | Release preconditions, via the GitHub API |
| [`scripts/candidate.sh`](scripts/candidate.sh) | Candidate coordinate checks and manifest, shared by Inspect and Promote |
| [`scripts/promote.sh`](scripts/promote.sh) | Promotion checks, signing, deployment bundle |
| [`scripts/configure-github.sh`](scripts/configure-github.sh) | Release repository settings |
| [`config/repos.json`](config/repos.json) | Allowed libraries, group, CI workflow, build command |
