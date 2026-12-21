#!/usr/bin/env bash
# Promote a staged release candidate: recompute its manifest, require the digest Inspect showed the approver,
# sign it, and assemble a Central Portal deployment bundle. Runs no project code.
# Inputs (env): STAGING (downloaded candidate dir), EXPECTED_MANIFEST_SHA256 (from Inspect), GROUP, VERSION,
#               PGP_SECRET_KEY (ASCII-armoured), BUNDLE (output zip path).
set -euo pipefail

fail() { echo "::error title=promote::$*"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)

# 1-3. Same normalisation, coordinate checks and manifest as Inspect; the digest must match what was approved.
manifest=$RUNNER_TEMP/MANIFEST.sha256
actual=$("$here/candidate.sh" "$STAGING" "$manifest")
[[ $actual == "$EXPECTED_MANIFEST_SHA256" ]] || fail "manifest digest $actual != Inspect's $EXPECTED_MANIFEST_SHA256"
echo "ok: candidate matches the manifest Inspect showed the approver"
cd "$STAGING"

# 4. Sign with the release key, in a throwaway keyring.
export GNUPGHOME=$(mktemp -d)
gpg --batch --quiet --import <<<"$PGP_SECRET_KEY"
fpr=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr/ {print $10; exit}')
while read -r f; do
  gpg --batch --yes --pinentry-mode loopback --passphrase '' --local-user "$fpr" --armor --detach-sign "$f"
  gpg --batch --quiet --verify "$f.asc" "$f"
  md5sum "$f" | cut -d' ' -f1 > "$f.md5"
  sha1sum "$f" | cut -d' ' -f1 > "$f.sha1"
done < <(cut -d' ' -f3- "$manifest")
gpg --batch --armor --export "$fpr" > "$RUNNER_TEMP/release-key.asc"
rm -rf "$GNUPGHOME"

# 5. Central Portal bundle: the Maven repository layout, zipped.
(cd repo && zip -q -r "$BUNDLE" .)
{
  echo "## Promoted: signed and bundled"
  echo "Signing key fingerprint: \`$fpr\`"
  echo
  echo "Bundle \`$(basename "$BUNDLE")\` sha256 \`$(sha256sum "$BUNDLE" | cut -d' ' -f1)\`, $(unzip -l "$BUNDLE" | tail -1 | awk '{print $2}') files."
  echo
  echo "**Dry run:** not uploaded. A real promotion would upload this bundle to the Central Portal as a deployment and publish it."
} >> "$GITHUB_STEP_SUMMARY"
