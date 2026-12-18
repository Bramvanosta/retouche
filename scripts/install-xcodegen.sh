#!/usr/bin/env bash
# CI: XcodeGen at one version, its archive checked against the sha256 below
# (GitHub's digest of the release asset), into <dir>; prints its bin folder.
#
#   scripts/install-xcodegen.sh <dir> >> "$GITHUB_PATH"
#
# To bump it: the new version, and its digest from
#   gh api repos/yonaskolb/XcodeGen/releases/tags/<version> --jq '.assets[] | select(.name == "xcodegen.zip") | .digest'
set -euo pipefail

VERSION=2.46.0
SHA256=4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806

dir=${1:?usage: install-xcodegen.sh <dir>}
mkdir -p "$dir"
zip="$dir/xcodegen.zip"
curl --fail --silent --show-error --location --retry 3 --output "$zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $zip" | shasum -a 256 -c >&2
rm -rf "$dir/xcodegen"
ditto -x -k "$zip" "$dir"
rm -f "$zip"
"$dir/xcodegen/bin/xcodegen" --version >&2
echo "$dir/xcodegen/bin"
