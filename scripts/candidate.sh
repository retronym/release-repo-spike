#!/usr/bin/env bash
# Normalise a downloaded release candidate, check its coordinates and write its manifest.
# Inspect runs it to show the approver what will be signed; Promote runs it again and must get the same digest.
# Runs no project code. Stage's own outputs are never trusted: everything here is recomputed from the files.
# Usage: candidate.sh <candidate dir> <manifest out>   env: GROUP, VERSION   stdout: manifest sha256
set -euo pipefail
fail() { echo "::error title=candidate::$*" >&2; exit 1; }
dir=$1 out=$2
cd "$dir"

[[ -d repo ]] || fail "candidate has no repo/ directory"
extra=$(find . -mindepth 1 -maxdepth 1 ! -name repo)
[[ -z $extra ]] || fail "unexpected top-level entries: $extra"
[[ -z $(find repo ! -type f ! -type d) ]] || fail "candidate contains links or special files"

# Checksums and metadata written by the build tool are dropped; Promote writes its own.
find repo -type f \( -name '*.md5' -o -name '*.sha1' -o -name '*.sha256' -o -name '*.sha512' -o -name 'maven-metadata*' \) -delete

# Only this release's coordinates: repo/<group path>/<artifact>/<version>/<artifact>-<version>[-classifier].<ext>
gpath=${GROUP//.//} v=${VERSION//./\\.}
n=0
while IFS= read -r -d '' f; do
  [[ $f =~ ^repo/$gpath/([A-Za-z0-9._-]+)/$v/([A-Za-z0-9._-]+)$ ]] || fail "unexpected path $f"
  art=${BASH_REMATCH[1]} file=${BASH_REMATCH[2]}
  [[ $file =~ ^${art//./\\.}-$v(-(sources|javadoc))?\.(jar|pom)$ ]] || fail "unexpected file name $f"
  n=$((n + 1))
done < <(find repo -type f -print0)
(( n > 0 )) || fail "candidate is empty"

find repo -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > "$out"
echo "ok: $n files at $GROUP:*:$VERSION" >&2
sha256sum "$out" | cut -d' ' -f1
