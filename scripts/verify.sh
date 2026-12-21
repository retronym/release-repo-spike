#!/usr/bin/env bash
# Decide whether REPO@TAG may be released, using only the GitHub API (no project code).
# Inputs (env): REPO, TAG, GH_TOKEN. Outputs (GITHUB_OUTPUT): sha, version, group, build.
set -euo pipefail

fail() { echo "::error title=verify::$*"; echo "**Rejected:** $*" >> "$GITHUB_STEP_SUMMARY"; exit 1; }
ok()   { echo "ok: $*"; echo "- $*" >> "$GITHUB_STEP_SUMMARY"; }

echo "## Verify \`$REPO\` \`$TAG\`" >> "$GITHUB_STEP_SUMMARY"

cfg=$(jq -ce --arg r "$REPO" '.[$r] // empty' config/repos.json) || fail "repository $REPO is not in config/repos.json"
[[ "$TAG" =~ ^v([0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?)$ ]] || fail "tag $TAG is not of the form vX.Y.Z[-suffix]"
version=${BASH_REMATCH[1]}
ok "repository is configured for release; version $version"

default=$(gh api "repos/$REPO" --jq .default_branch)

# The default branch must currently require pull requests (a setting in the source repo; checked, not trusted).
gh api "repos/$REPO/rules/branches/$default" --jq '[.[].type] | index("pull_request")' | grep -qv null \
  || fail "$default has no active rule requiring pull requests"
ok "\`$default\` requires pull requests"

# Annotated tag only: a lightweight tag points straight at a commit.
ref=$(gh api "repos/$REPO/git/ref/tags/$TAG" 2>/dev/null) || fail "tag $TAG does not exist"
[[ $(jq -r .object.type <<<"$ref") == tag ]] || fail "tag $TAG is a lightweight tag; an annotated tag is required"
tagobj=$(gh api "repos/$REPO/git/tags/$(jq -r .object.sha <<<"$ref")")
[[ $(jq -r .object.type <<<"$tagobj") == commit ]] || fail "tag $TAG does not point at a commit"
sha=$(jq -r .object.sha <<<"$tagobj")
ok "annotated tag by $(jq -r '.tagger.name' <<<"$tagobj") → \`$sha\` (signature verified: $(jq -r .verification.verified <<<"$tagobj"))"

# On the default branch: the commit is an ancestor of (or equal to) its head.
status=$(gh api "repos/$REPO/compare/$sha...$default" --jq .status)
[[ $status == ahead || $status == identical ]] || fail "commit $sha is not on $default (compare status: $status)"
ok "commit is on \`$default\`"

# Reached via a merged PR into the default branch whose merge commit is this commit.
pr=$(gh api "repos/$REPO/commits/$sha/pulls" | jq -c --arg b "$default" --arg s "$sha" \
  '[.[] | select(.merged_at != null and .base.ref == $b and .merge_commit_sha == $s)] | first // empty')
[[ -n $pr ]] || fail "commit $sha is not the merge commit of a pull request into $default"
num=$(jq -r .number <<<"$pr"); author=$(jq -r .user.login <<<"$pr"); head=$(jq -r .head.sha <<<"$pr"); merged_at=$(jq -r .merged_at <<<"$pr")
ok "merge commit of PR [#$num]($(jq -r .html_url <<<"$pr")) by $author"

# Approved by a maintainer other than the PR author, on the PR's final head commit, before the merge.
approver=$(gh api --paginate "repos/$REPO/pulls/$num/reviews" | jq -rs --arg a "$author" --arg h "$head" --arg m "$merged_at" \
  '[.[][] | select(.state == "APPROVED" and .user.login != $a and .commit_id == $h and .submitted_at <= $m
     and (.author_association | IN("OWNER","MEMBER","COLLABORATOR")))] | first | .user.login // empty')
[[ -n $approver ]] || fail "PR #$num has no approval of its final commit, before the merge, by a maintainer other than its author"
ok "PR approved by $approver"

# CI green: the configured CI workflow ran on push for this exact commit and succeeded.
ci=$(jq -r .ci_workflow <<<"$cfg")
run=$(gh api "repos/$REPO/actions/runs?head_sha=$sha&event=push&per_page=100" | jq -c --arg p "$ci" \
  '[.workflow_runs[] | select(.path == $p)] | sort_by(.run_number) | last // empty')
[[ -n $run ]] || fail "no $ci run on push for $sha"
[[ $(jq -r .conclusion <<<"$run") == success ]] || fail "$ci on $sha concluded '$(jq -r '.conclusion // .status' <<<"$run")'"
ok "CI [$ci]($(jq -r .html_url <<<"$run")) succeeded"

# For the approver: what changed since the previous release tag, flagging build and workflow files.
prev=$( { gh api --paginate "repos/$REPO/tags" --jq '.[].name' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; echo "$TAG"; } \
  | sort -uV | grep -B1 -x -- "$TAG" | head -1)
[[ $prev == "$TAG" ]] && prev=
{
  echo "### Changes since previous release"
  if [[ -n $prev ]]; then
    cmp=$(gh api "repos/$REPO/compare/$prev...$sha")
    echo "[\`$prev...$TAG\`]($(jq -r .html_url <<<"$cmp")): $(jq -r '.total_commits' <<<"$cmp") commits"
    echo
    echo "Build-affecting files changed (review these first):"
    files=$(jq -r '.files[].filename | select(test("(\\.sbt$|^project/|^\\.github/|\\.mill$|\\.sc$|pom\\.xml$|\\.gradle(\\.kts)?$)")) | "- `" + . + "`"' <<<"$cmp")
    echo "${files:-- none}"
  else
    echo "No previous release tag; review the full tree at \`$sha\`."
  fi
} >> "$GITHUB_STEP_SUMMARY"

{
  echo "sha=$sha"
  echo "version=$version"
  echo "group=$(jq -r .group <<<"$cfg")"
  echo "build=$(jq -r .build <<<"$cfg")"
} >> "$GITHUB_OUTPUT"
