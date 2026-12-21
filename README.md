# release-repo-spike

A spike of releasing JVM libraries from a separate release repository. Source repositories hold no publishing credentials; this repository holds the only release workflow and the signing key, in an environment that requires a human approval.

- [`release.yml`](.github/workflows/release.yml): Verify → Build → Publish, dispatched by hand with a repository and tag.
- [`poll.yml`](.github/workflows/poll.yml): optional scheduled dispatch for new tags.
- [`config/repos.json`](config/repos.json): which repositories may be released, their Maven group and build command.
- [SPIKE.md](SPIKE.md): what was built, what enforces each check, test results and open questions.

Publishing is a dry run: Publish signs the artifacts with a throwaway test key and builds a Central Portal bundle, but uploads nothing.

```
gh workflow run release.yml -R retronym/release-repo-spike -f repo=retronym/release-spike-lib -f tag=v0.1.0
```
