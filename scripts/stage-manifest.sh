#!/usr/bin/env bash
# Run in the Stage job after the project build: keep only the release candidate's files, hash them,
# and show the hashes in the job summary so the approver sees what Promote will sign.
# Inputs (env): STAGING. Outputs (GITHUB_OUTPUT): manifest_sha256.
set -euo pipefail
cd "$STAGING"
find repo -type f \( -name '*.md5' -o -name '*.sha1' -o -name 'maven-metadata*' \) -delete
find repo -type f | sort | xargs sha256sum > MANIFEST.sha256
digest=$(sha256sum MANIFEST.sha256 | cut -d' ' -f1)
echo "manifest_sha256=$digest" >> "$GITHUB_OUTPUT"
{
  echo "## Staged release candidate (unsigned)"
  echo "Manifest sha256: \`$digest\`"
  echo
  echo '```'
  sed 's|  repo/|  |' MANIFEST.sha256
  echo '```'
} >> "$GITHUB_STEP_SUMMARY"
