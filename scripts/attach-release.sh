#!/usr/bin/env bash
# Release pipeline: attach the signed files to the tag's release.
#
#   scripts/attach-release.sh <dir>
#
# release.yml's `attach` job runs it on the files the signing job made
# (<dir>, already checked against that job's sums). It writes SHA256SUMS.txt
# and uploads with `--clobber`: a re-run replaces what an earlier run
# attached, public release or not.
#
# Except the update the feed already serves. Once `publish` has put this
# version in the appcast, installed copies are told to download this
# Retouche-<version>.zip and check it against the signature the appcast
# carries: a re-run must not swap it. So the published archive and its .sig
# are kept: downloaded into <dir> in place of the new ones (so the sums list
# them), checked against the key the app trusts, and not uploaded again.
# Everything else (the DMG) is replaced as before.
#
# Environment: GH_TOKEN (contents: write), GH_REPO (owner/name), GITHUB_REF_NAME;
# INFO_PLIST, the Info.plist whose key the archive is checked against, for the tests.
set -euo pipefail

dir=${1:-}
tag=${GITHUB_REF_NAME:?GITHUB_REF_NAME is the tag}
die() {
  echo "::error::attach-release: $*"
  exit 1
}
[ -d "$dir" ] || die "usage: attach-release.sh <dir>"
here=$(cd "$(dirname "$0")" && pwd)
version=${tag#v}
archive="Retouche-$version.zip"
sums=SHA256SUMS.txt

# Is this version in the appcast? (No feed yet: nothing is published.)
appcast=$(gh release download update-feed --pattern appcast.xml --output - 2>/dev/null || true)
frozen=()
if printf '%s\n' "$appcast" | grep -Fq "<sparkle:shortVersionString>$version</sparkle:shortVersionString>"; then
  frozen=("$archive" "$archive.sig")
  kept=$(mktemp -d)
  for f in "${frozen[@]}"; do
    gh release download "$tag" --pattern "$f" --dir "$kept" --clobber
    [ -f "$kept/$f" ] || die "the appcast serves $version but $f is not on the release: fix the release by hand"
  done
  node "$here/sparkle-eddsa.mjs" verify "$kept/$archive" --signature "$kept/$archive.sig" \
    --plist "${INFO_PLIST:-$here/../RetoucheApp/Retouche/Info.plist}" ||
    die "the published $archive does not match its published signature"
  for f in "${frozen[@]}"; do
    if [ -f "$dir/$f" ] && ! cmp -s "$dir/$f" "$kept/$f"; then
      echo "::notice::$f: the feed already serves the published one; this run's is not attached"
    fi
    cp "$kept/$f" "$dir/$f"
  done
  rm -rf "$kept"
fi

rm -f "$dir/$sums"
(cd "$dir" && find . -maxdepth 1 -type f ! -name '.*' ! -name "$sums*" | sed 's|^\./||' | LC_ALL=C sort |
  xargs shasum -a 256 >"$sums.part" && mv "$sums.part" "$sums")
cat "$dir/$sums"

upload=()
for f in "$dir"/*; do
  name=$(basename "$f")
  skip=false
  for k in ${frozen[@]+"${frozen[@]}"}; do [ "$k" = "$name" ] && skip=true; done
  $skip || upload+=("$f")
done
gh release upload "$tag" "${upload[@]}" --clobber
