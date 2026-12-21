#!/usr/bin/env bash
# Apply the release repository's GitHub settings. Run once by an admin, with a gh login that has repo scope.
# Usage: scripts/configure-github.sh <owner/repo> <reviewer-login> <armoured-secret-key-file>
set -euo pipefail
repo=$1 reviewer=$2 keyfile=$3
reviewer_id=$(gh api "users/$reviewer" --jq .id)

# Environment `release`: a required reviewer who did not trigger the run, no admin bypass, only from main.
gh api -X PUT "repos/$repo/environments/release" --input - <<EOF
{"wait_timer": 0, "prevent_self_review": true, "can_admins_bypass": false,
 "reviewers": [{"type": "User", "id": $reviewer_id}],
 "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
EOF
gh api -X POST "repos/$repo/environments/release/deployment-branch-policies" -f name=main -f type=branch

# The signing key exists only as a secret of that environment.
gh secret set PGP_SECRET_KEY --env release -R "$repo" < "$keyfile"

# main changes only through pull requests; no force-push or deletion; nobody bypasses.
gh api -X POST "repos/$repo/rulesets" --input - <<'EOF'
{"name": "main", "target": "branch", "enforcement": "active", "bypass_actors": [],
 "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
 "rules": [{"type": "deletion"}, {"type": "non_fast_forward"},
  {"type": "pull_request", "parameters": {"required_approving_review_count": 0, "dismiss_stale_reviews_on_push": true,
   "require_code_owner_review": false, "require_last_push_approval": false, "required_review_thread_resolution": false,
   "allowed_merge_methods": ["merge", "squash"]}}]}
EOF

# Workflow tokens default to read-only and cannot approve pull requests.
gh api -X PUT "repos/$repo/actions/permissions/workflow" -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false

gh api "repos/$repo/environments/release" --jq '{name, can_admins_bypass, protection_rules: [.protection_rules[] | {type, prevent_self_review, reviewers: [.reviewers[]?.reviewer.login]}], deployment_branch_policy}'
