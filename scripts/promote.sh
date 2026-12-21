#!/usr/bin/env bash
# Promote a staged release candidate: check it against the manifest the Stage job produced, sign it,
# and assemble a Central Portal deployment bundle. Runs no project code.
# Inputs (env): STAGING (downloaded candidate dir), EXPECTED_MANIFEST_SHA256, GROUP, VERSION,
#               PGP_SECRET_KEY (ASCII-armoured), BUNDLE (output zip path).
set -euo pipefail

fail() { echo "::error title=promote::$*"; exit 1; }
cd "$STAGING"

# 1. The manifest is the one whose digest the approver saw in the Stage job summary.
actual=$(sha256sum MANIFEST.sha256 | cut -d' ' -f1)
[[ $actual == "$EXPECTED_MANIFEST_SHA256" ]] || fail "manifest digest $actual != Stage output $EXPECTED_MANIFEST_SHA256"

# 2. Every file matches the manifest, and nothing outside it is present.
sha256sum --strict -c MANIFEST.sha256
diff <(cut -d' ' -f3- MANIFEST.sha256 | sort) <(find repo -type f | sort) || fail "files differ from the manifest"

# 3. Only this release's coordinates: <group path>/<artifact>/<version>/<artifact>-<version>[-classifier].<ext>
gpath=${GROUP//.//}
while read -r f; do
  [[ $f =~ ^repo/$gpath/([A-Za-z0-9._-]+)/${VERSION//./\\.}/([A-Za-z0-9._-]+)$ ]] || fail "unexpected path $f"
  art=${BASH_REMATCH[1]}; file=${BASH_REMATCH[2]}
  [[ $file =~ ^$art-${VERSION//./\\.}(-(sources|javadoc))?\.(jar|pom)$ ]] || fail "unexpected file name $f"
done < <(cut -d' ' -f3- MANIFEST.sha256)
echo "ok: $(wc -l < MANIFEST.sha256) files match the manifest and the coordinates $GROUP:*:$VERSION"

# 4. Sign with the release key, in a throwaway keyring.
export GNUPGHOME=$(mktemp -d)
gpg --batch --quiet --import <<<"$PGP_SECRET_KEY"
fpr=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr/ {print $10; exit}')
while read -r f; do
  gpg --batch --yes --pinentry-mode loopback --passphrase '' --local-user "$fpr" --armor --detach-sign "$f"
  gpg --batch --quiet --verify "$f.asc" "$f"
  md5sum "$f" | cut -d' ' -f1 > "$f.md5"
  sha1sum "$f" | cut -d' ' -f1 > "$f.sha1"
done < <(cut -d' ' -f3- MANIFEST.sha256)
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
